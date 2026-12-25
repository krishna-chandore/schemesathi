"""Background personalized eligibility snapshots and deduplicated notification dispatch."""

from __future__ import annotations

import hashlib
import json
import logging
import os
import re
from datetime import datetime, timedelta, timezone
from typing import Any, Callable, Dict, Iterable, List, Optional, Sequence, Tuple
from urllib.request import Request, urlopen

from pymongo import ASCENDING, ReturnDocument, UpdateOne
from pymongo.errors import DuplicateKeyError

from . import eligibility_engine as ee
import evidence
from user_profile_service import UserProfileService

logger = logging.getLogger("schemesathi.matcher")


class NotificationDispatcher:
    """Delivers notifications to webhook endpoints with persistent delivery & retry state."""

    def __init__(
        self,
        webhook_url: Optional[str] = None,
        post_fn: Optional[Callable[[str, dict], Any]] = None,
        notifications_col: Any = None,
    ) -> None:
        self.webhook_url = (webhook_url or os.getenv("NOTIFY_WEBHOOK_URL", "")).strip()
        self.post_fn = post_fn
        self.notifications_col = notifications_col

    def _send_one(self, row: Dict[str, Any]) -> Tuple[bool, Optional[str]]:
        payload = {
            "clerk_user_id": row["clerk_user_id"],
            "category": row["category"],
            "scheme_key": row.get("scheme_slug"),
            "title": row["title"],
            "message": row["message"],
            "action_url": row.get("action_url"),
            "timestamp": row.get("timestamp"),
        }
        try:
            if self.post_fn is not None:
                self.post_fn(self.webhook_url, payload)
            else:
                req = Request(
                    self.webhook_url,
                    data=json.dumps(payload).encode("utf-8"),
                    headers={"Content-Type": "application/json", "User-Agent": "SchemeSathi-Notifier/1.0"},
                    method="POST",
                )
                with urlopen(req, timeout=4):
                    pass
            return True, None
        except Exception as exc:
            err = f"{type(exc).__name__}: {exc}"[:200]
            logger.warning("Notification webhook dispatch failed (queued for retry): %s", err)
            return False, err

    def dispatch(
        self,
        items: Sequence[Dict[str, Any]],
        max_retries: int = 5,
        notifications_col: Any = None,
    ) -> Dict[str, int]:
        if not self.webhook_url or not items:
            return {"delivered": 0, "failed": 0}
        target_col = notifications_col if notifications_col is not None else self.notifications_col
        now = datetime.now(timezone.utc)
        delivered = failed = 0
        for row in items:
            ok, err = self._send_one(row)
            attempts = int(row.get("delivery_attempts") or 0) + 1
            if ok:
                delivered += 1
                update_doc = {
                    "$set": {
                        "delivery_status": "delivered",
                        "delivery_attempts": attempts,
                        "delivered_at": now,
                        "next_delivery_retry_at": None,
                        "last_delivery_error": None,
                    }
                }
            else:
                failed += 1
                exhausted = attempts >= max_retries
                backoff_secs = min(3600, 60 * (2 ** (attempts - 1)))
                update_doc = {
                    "$set": {
                        "delivery_status": "exhausted" if exhausted else "failed_retrying",
                        "delivery_attempts": attempts,
                        "next_delivery_retry_at": None if exhausted else (now + timedelta(seconds=backoff_secs)),
                        "last_delivery_error": err,
                    }
                }
            if target_col is not None and row.get("dedup_key"):
                target_col.update_one(
                    {"clerk_user_id": row["clerk_user_id"], "dedup_key": row["dedup_key"]},
                    update_doc,
                )
        return {"delivered": delivered, "failed": failed}

    def retry_pending(self, notifications_col: Any, limit: int = 100, max_retries: int = 5) -> Dict[str, int]:
        """Retry previously failed notification deliveries whose backoff window elapsed."""
        if not self.webhook_url or notifications_col is None:
            return {"retried": 0, "delivered": 0, "failed": 0}
        now = datetime.now(timezone.utc)
        self.notifications_col = notifications_col
        due = list(
            notifications_col.find(
                {
                    "delivery_status": {"$in": ["pending", "failed_retrying"]},
                    "delivery_attempts": {"$lt": max_retries},
                    "$or": [
                        {"next_delivery_retry_at": None},
                        {"next_delivery_retry_at": {"$exists": False}},
                        {"next_delivery_retry_at": {"$lte": now}},
                    ],
                },
                {"_id": 0},
            ).limit(limit)
        )
        res = self.dispatch(due, max_retries=max_retries, notifications_col=notifications_col)
        return {"retried": len(due), **res}


def _relevance_sort_key(item: Dict[str, Any], user_occ: str) -> tuple:
    title = (item.get("scheme_title") or "").lower()
    cat = str(item.get("category") or "").lower()
    desc = (item.get("description") or "").lower()
    occ_boost = 0
    if "student" in user_occ:
        if any(k in title or k in cat or k in desc for k in ("scholarship", "education", "student", "shiksha", "chhatravritti")):
            occ_boost = 2
        elif any(k in title or k in cat for k in ("agriculture", "gau", "krshak", "farmer")):
            occ_boost = -1
    elif "farmer" in user_occ:
        if any(k in title or k in cat or k in desc for k in ("kisan", "farmer", "agriculture", "krishi", "krshak")):
            occ_boost = 2
    return (item.get("match_percentage", 0), occ_boost)


class BackgroundEligibilityMatcher:
    """Computes user eligibility snapshots and emits idempotent deduplicated notifications."""

    def __init__(
        self,
        *,
        schemes_col: Any,
        profiles_col: Any,
        snapshots_col: Any,
        notifications_col: Any,
        dispatcher: Optional[NotificationDispatcher] = None,
        deadline_alert_days: int = 14,
    ) -> None:
        self.schemes_col = schemes_col
        self.profiles_col = profiles_col
        self.snapshots_col = snapshots_col
        self.notifications_col = notifications_col
        self.dispatcher = dispatcher or NotificationDispatcher(notifications_col=notifications_col)
        self.deadline_alert_days = deadline_alert_days
        self._ensure_indexes()

    def _ensure_indexes(self) -> None:
        try:
            self.snapshots_col.create_index([("clerk_user_id", ASCENDING)], unique=True, name="uniq_snapshot_user")
            self.notifications_col.create_index(
                [("clerk_user_id", ASCENDING), ("dedup_key", ASCENDING)],
                unique=True,
                name="uniq_user_notification_dedup",
            )
        except Exception:
            pass

    @staticmethod
    def _public_filter(today_iso: str) -> Dict[str, Any]:
        return {
            "published": True,
            "approval_status": "approved",
            "is_active": {"$ne": False},
            "$and": [{"$or": [{"official_expiry_date": None}, {"official_expiry_date": {"$gte": today_iso}}]}],
        }

    def _load_rules(self, doc: Dict[str, Any]) -> ee.StructuredSchemeRules:
        if isinstance(doc.get("structured_rules"), dict):
            try:
                return ee.StructuredSchemeRules.model_validate(doc["structured_rules"])
            except Exception:
                pass
        data = doc.get("data") or {}
        return ee.StructuredRuleExtractor.extract_from_scheme(
            scheme_key=doc.get("scheme_key") or "unknown",
            name=doc.get("name") or data.get("title") or "Scheme",
            state=doc.get("state") or data.get("state"),
            raw_eligibility=data.get("eligibility") or doc.get("original_eligibility_text") or "",
            raw_documents=data.get("documents_required") or doc.get("original_documents_text") or "",
            source_url=doc.get("source_url"),
            auto_approve=False,
        )

    def evaluate_profile_snapshot(self, saved_profile: Dict[str, Any], limit: int = 50) -> Dict[str, Any]:
        """Compute full personalized snapshot & persist idempotent notifications for one user."""
        uid = saved_profile["clerk_user_id"]
        profile = UserProfileService.to_engine_profile(saved_profile)
        today = ee._today_ist()
        today_iso = today.isoformat()
        now = datetime.now(timezone.utc)

        prior = self.snapshots_col.find_one({"clerk_user_id": uid}) or {}
        prior_eligible = set(prior.get("eligible_keys") or [])

        query: Dict[str, Any] = self._public_filter(today_iso)
        if profile.state and profile.state.strip().lower() != "all states":
            import indian_states as ist
            canon = ist.canonical_state(profile.state)
            state_terms = [re.escape(profile.state.strip())]
            if canon and canon != ist.CENTRAL and canon.casefold() != profile.state.strip().casefold():
                state_terms.append(re.escape(canon))
            state_pat = "^(?:" + "|".join(state_terms) + ")$"
            query["$or"] = [
                {"state": re.compile(state_pat, re.IGNORECASE)},
                {"state": re.compile(r"^(all\s*india|national|central)$", re.IGNORECASE)},
                {"data.level": re.compile(r"central", re.IGNORECASE)},
            ]

        eligible_list: List[Dict[str, Any]] = []
        needs_more_info_list: List[Dict[str, Any]] = []
        application_closed_list: List[Dict[str, Any]] = []
        ineligible_list: List[Dict[str, Any]] = []
        pending_alerts: List[Dict[str, Any]] = []

        reminders_on = bool(saved_profile.get("reminders_enabled"))
        cutoff_deadline = (today + timedelta(days=self.deadline_alert_days)).isoformat()

        for doc in self.schemes_col.find(query, {"history": 0}):
            rules = self._load_rules(doc)
            res_dict = evidence.guidance(doc, rules, profile)
            if not res_dict.get("citations"):
                continue

            data = doc.get("data") or {}
            title = data.get("title") or doc.get("name") or rules.scheme_key
            res_dict["scheme_title"] = res_dict["name"] = res_dict["title"] = title
            res_dict["category"] = data.get("categories") or data.get("category") or "General"
            res_dict["benefits"] = data.get("benefits") or ""
            res_dict["description"] = data.get("description") or ""
            res_dict["level"] = data.get("level") or ""
            res_dict["state"] = doc.get("state") or data.get("state")
            res_dict["tags"] = data.get("tags") or []
            res_dict["official_link"] = res_dict.get("source_url")

            if res_dict["status"] == ee.EvaluationStatus.ELIGIBLE:
                if not res_dict["is_application_open"]:
                    application_closed_list.append(res_dict)
                else:
                    eligible_list.append(res_dict)
                    if reminders_on and rules.scheme_key not in prior_eligible:
                        pending_alerts.append({
                            "clerk_user_id": uid,
                            "dedup_key": f"eligible:{rules.scheme_key}:v{rules.rule_version}",
                            "title": title,
                            "message": "Newly matched: Your profile satisfies all reviewed eligibility conditions.",
                            "category": "newly_eligible",
                            "priority": "high",
                            "action_url": res_dict.get("source_url"),
                            "scheme_slug": rules.scheme_key,
                            "timestamp": today_iso,
                            "created_at": now,
                            "is_read": False,
                        })
            elif res_dict["status"] == ee.EvaluationStatus.NEEDS_MORE_INFORMATION:
                needs_more_info_list.append(res_dict)
            else:
                ineligible_list.append(res_dict)

            if reminders_on and res_dict["status"] != ee.EvaluationStatus.INELIGIBLE:
                rev = int(doc.get("revision") or rules.rule_version or 1)
                if doc.get("policy_changed_at") and doc.get("rule_diff_summary"):
                    pending_alerts.append({
                        "clerk_user_id": uid,
                        "dedup_key": f"policy:{rules.scheme_key}:rev{rev}",
                        "title": title,
                        "message": f"Policy update: {doc['rule_diff_summary']}",
                        "category": "policy_change",
                        "priority": "medium",
                        "action_url": res_dict.get("source_url"),
                        "scheme_slug": rules.scheme_key,
                        "timestamp": today_iso,
                        "created_at": now,
                        "is_read": False,
                    })

                deadline = rules.application_end_date or rules.official_expiry_date
                if deadline and today_iso <= deadline <= cutoff_deadline:
                    pending_alerts.append({
                        "clerk_user_id": uid,
                        "dedup_key": f"deadline:{rules.scheme_key}:{deadline}",
                        "title": title,
                        "message": f"Deadline approaching on {deadline}",
                        "category": "urgent",
                        "priority": "urgent",
                        "action_url": res_dict.get("source_url"),
                        "scheme_slug": rules.scheme_key,
                        "timestamp": today_iso,
                        "created_at": now,
                        "is_read": False,
                    })

                missing_docs = res_dict.get("mandatory_documents_missing") or res_dict.get("missing_documents") or []
                if missing_docs:
                    digest = hashlib.sha1("|".join(sorted(missing_docs)).encode("utf-8")).hexdigest()[:10]
                    preview = ", ".join(missing_docs[:2])
                    if len(missing_docs) > 2:
                        preview += f" (+{len(missing_docs) - 2} more)"
                    pending_alerts.append({
                        "clerk_user_id": uid,
                        "dedup_key": f"doc:{rules.scheme_key}:{digest}",
                        "title": title,
                        "message": f"Missing documents: {preview}",
                        "category": "document_missing",
                        "priority": "high",
                        "action_url": res_dict.get("source_url"),
                        "scheme_slug": rules.scheme_key,
                        "timestamp": today_iso,
                        "created_at": now,
                        "is_read": False,
                    })

        user_occ = (profile.occupation or "").lower()
        eligible_list.sort(key=lambda it: _relevance_sort_key(it, user_occ), reverse=True)
        needs_more_info_list.sort(key=lambda it: _relevance_sort_key(it, user_occ), reverse=True)

        total = sum(map(len, (eligible_list, needs_more_info_list, application_closed_list, ineligible_list)))
        snapshot = {
            "clerk_user_id": uid,
            "summary": {
                "total_evaluated": total,
                "eligible_count": len(eligible_list),
                "needs_more_info_count": len(needs_more_info_list),
                "application_closed_count": len(application_closed_list),
                "ineligible_count": len(ineligible_list),
            },
            "citizen": {
                "full_name": profile.full_name,
                "state": profile.state,
                "occupation": profile.occupation,
                "calculated_age": profile.calculate_age(),
            },
            "eligible_keys": sorted(x["scheme_key"] for x in eligible_list),
            "eligible": eligible_list[:limit],
            "needs_more_information": needs_more_info_list[:limit],
            "application_closed": application_closed_list[:limit],
            "ineligible": ineligible_list[:limit],
            "profile_updated_at": saved_profile.get("updated_at"),
            "computed_at": now,
        }

        prof_updated_at = saved_profile.get("updated_at")
        if isinstance(prof_updated_at, str):
            try:
                prof_updated_at = datetime.fromisoformat(prof_updated_at.replace("Z", "+00:00"))
            except ValueError:
                prof_updated_at = None
        snapshot["profile_updated_at"] = prof_updated_at
        snap_filter: Dict[str, Any] = {"clerk_user_id": uid}
        if prof_updated_at is not None:
            snap_filter["$or"] = [
                {"profile_updated_at": None},
                {"profile_updated_at": {"$exists": False}},
                {"profile_updated_at": {"$lte": prof_updated_at}},
            ]
        snap_res = None
        accepted = False
        try:
            snap_res = self.snapshots_col.update_one(snap_filter, {"$set": snapshot}, upsert=True)
            accepted = bool(snap_res.matched_count or snap_res.upserted_id is not None)
        except DuplicateKeyError:
            # A newer snapshot was written concurrently; ignore the stale write safely.
            accepted = False

        newly_created: List[Dict[str, Any]] = []
        if accepted and pending_alerts:
            latest_prof = self.profiles_col.find_one({"clerk_user_id": uid})
            if latest_prof is not None:
                latest_updated = latest_prof.get("updated_at")
                if isinstance(latest_updated, str):
                    try:
                        latest_updated = datetime.fromisoformat(latest_updated.replace("Z", "+00:00"))
                    except ValueError:
                        latest_updated = None
                prof_changed = (
                    (prof_updated_at is not None and latest_updated is not None and latest_updated > prof_updated_at)
                    or (prof_updated_at is None and latest_updated is not None)
                )
                consent_changed = bool(latest_prof.get("sensitive_consent")) != bool(saved_profile.get("sensitive_consent"))
                if not prof_changed and not consent_changed and bool(latest_prof.get("reminders_enabled")):
                    for item in pending_alerts:
                        item.setdefault("delivery_status", "pending")
                        item.setdefault("delivery_attempts", 0)
                    ops = [
                        UpdateOne(
                            {"clerk_user_id": item["clerk_user_id"], "dedup_key": item["dedup_key"]},
                            {"$setOnInsert": item},
                            upsert=True,
                        )
                        for item in pending_alerts
                    ]
                    res = self.notifications_col.bulk_write(ops, ordered=False)
                    if res.upserted_count:
                        upserted_ids = set(res.upserted_ids.values())
                        newly_created = list(self.notifications_col.find({"_id": {"$in": list(upserted_ids)}}, {"_id": 0}))
                        self.dispatcher.dispatch(newly_created, notifications_col=self.notifications_col)

        return {
            "snapshot": snapshot,
            "snapshot_accepted": accepted,
            "notifications_created": len(newly_created),
        }

    def recalculate_affected_users(
        self,
        *,
        changed_states: Optional[Iterable[str]] = None,
        batch_size: int = 200,
        max_users: Optional[int] = None,
    ) -> Dict[str, int]:
        """Paginate through ALL affected citizen profiles via _id keyset cursor (no 500-user cap)."""
        states = {s.strip() for s in (changed_states or []) if s and s.strip()}
        base_query: Dict[str, Any] = {"clerk_user_id": {"$type": "string"}}
        if states and not any(s.casefold() in ("central", "all india", "national") for s in states):
            base_query["$or"] = [
                {"state": {"$in": list(states)}},
                {"state": None},
                {"state": {"$exists": False}},
            ]

        users_updated = 0
        alerts_created = 0
        last_id = None
        while True:
            page_query = dict(base_query)
            if last_id is not None:
                page_query["_id"] = {"$gt": last_id}
            take = batch_size if max_users is None else min(batch_size, max(0, max_users - users_updated))
            if max_users is not None and take <= 0:
                break
            batch = list(self.profiles_col.find(page_query).sort([("_id", ASCENDING)]).limit(take))
            if not batch:
                break
            for prof in batch:
                last_id = prof["_id"]
                out = self.evaluate_profile_snapshot(prof)
                users_updated += 1
                alerts_created += out["notifications_created"]
            if len(batch) < take:
                break
        return {"users_recalculated": users_updated, "notifications_created": alerts_created}


class BackgroundTaskQueue:
    """Durable MongoDB task queue with atomic find_one_and_update leasing and revision checks."""

    def __init__(self, tasks_col: Any, worker_id: Optional[str] = None) -> None:
        self.tasks_col = tasks_col
        self.worker_id = worker_id or f"worker-{os.getpid()}"
        try:
            self.tasks_col.create_index([("task_key", ASCENDING)], unique=True, name="uniq_bg_task_key")
            self.tasks_col.create_index([("status", ASCENDING), ("next_run_at", ASCENDING)], name="bg_task_due")
        except Exception:
            pass

    def enqueue_user_recompute(self, clerk_user_id: str) -> None:
        now = datetime.now(timezone.utc)
        self.tasks_col.update_one(
            {"task_key": f"recompute_user:{clerk_user_id}"},
            {
                "$set": {
                    "task_type": "recompute_user",
                    "clerk_user_id": clerk_user_id,
                    "status": "pending",
                    "next_run_at": now,
                    "lease_until": None,
                    "claimed_by": None,
                    "lease_id": None,
                    "updated_at": now,
                },
                "$inc": {"task_revision": 1},
                "$setOnInsert": {"attempts": 0, "created_at": now},
            },
            upsert=True,
        )

    def claim_next(self, lease_seconds: int = 300) -> Optional[Dict[str, Any]]:
        """Atomically claim one due pending or expired-lease task for exclusive processing."""
        from uuid import uuid4
        now = datetime.now(timezone.utc)
        return self.tasks_col.find_one_and_update(
            {
                "$or": [
                    {"status": "pending", "next_run_at": None},
                    {"status": "pending", "next_run_at": {"$lte": now}},
                    {"status": "processing", "lease_until": {"$lte": now}},
                ]
            },
            {
                "$set": {
                    "status": "processing",
                    "claimed_by": self.worker_id,
                    "lease_id": uuid4().hex,
                    "claimed_at": now,
                    "lease_until": now + timedelta(seconds=lease_seconds),
                    "updated_at": now,
                }
            },
            sort=[("next_run_at", ASCENDING), ("_id", ASCENDING)],
            return_document=ReturnDocument.AFTER,
        )

    def _ownership_filter(
        self,
        job_id: Any,
        claimed_rev: Any,
        claimed_lease: Any,
    ) -> Dict[str, Any]:
        flt: Dict[str, Any] = {
            "_id": job_id,
            "status": "processing",
            "claimed_by": self.worker_id,
            "lease_id": claimed_lease,
        }
        if claimed_rev is not None:
            flt["task_revision"] = claimed_rev
        return flt

    def process_pending(
        self,
        matcher: BackgroundEligibilityMatcher,
        batch_size: int = 100,
        max_attempts: int = 5,
    ) -> Dict[str, int]:
        processed = succeeded = failed = stale_dropped = 0
        while processed < batch_size:
            job = self.claim_next()
            if not job:
                break
            processed += 1
            claimed_rev = job.get("task_revision")
            claimed_lease = job.get("lease_id")
            own_filter = self._ownership_filter(job["_id"], claimed_rev, claimed_lease)
            uid = job.get("clerk_user_id")
            try:
                prof = matcher.profiles_col.find_one({"clerk_user_id": uid}) if uid else None
                if prof:
                    matcher.evaluate_profile_snapshot(prof)
                done_res = self.tasks_col.update_one(
                    own_filter,
                    {
                        "$set": {
                            "status": "done",
                            "completed_at": datetime.now(timezone.utc),
                            "lease_until": None,
                            "claimed_by": None,
                            "lease_id": None,
                            "last_error": None,
                        }
                    },
                )
                if done_res.matched_count:
                    succeeded += 1
                else:
                    stale_dropped += 1
            except Exception as exc:
                attempts = int(job.get("attempts") or 0) + 1
                exhausted = attempts >= max_attempts
                backoff = min(3600, 30 * (2 ** (attempts - 1)))
                fail_res = self.tasks_col.update_one(
                    own_filter,
                    {
                        "$set": {
                            "status": "failed" if exhausted else "pending",
                            "attempts": attempts,
                            "lease_until": None,
                            "claimed_by": None,
                            "lease_id": None,
                            "next_run_at": None if exhausted else (datetime.now(timezone.utc) + timedelta(seconds=backoff)),
                            "last_error": f"{type(exc).__name__}: {exc}"[:200],
                            "updated_at": datetime.now(timezone.utc),
                        }
                    },
                )
                if fail_res.matched_count:
                    failed += 1
                else:
                    stale_dropped += 1
        return {"processed": processed, "succeeded": succeeded, "failed": failed, "stale_dropped": stale_dropped}
