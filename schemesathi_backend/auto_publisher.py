"""Machine-validated auto-publication of extracted scheme rules.

Never lowers evidence guarantees: a candidate is published only when an authentic
official HTTPS government HTML/PDF page (.gov.in / .nic.in) supplies verbatim
quotations covering every clear rule condition and required document and passes
both structural coverage and semantic entailment checks.
"""

from __future__ import annotations

import hashlib
import re
from datetime import date, datetime, timedelta, timezone
from typing import Any, Callable, Dict, List, Optional, Tuple
from urllib.parse import urlsplit

import eligibility_engine as ee
import evidence
from official_sources import candidate_links, public_url
from state_directories import DIRECTORIES


def _sentence_windows(page_text: str) -> List[str]:
    clean = " ".join((page_text or "").split())
    if not clean:
        return []
    parts = re.split(r"(?<=[.;!?])\s+|\s{2,}", clean)
    windows: List[str] = []
    for part in parts:
        p = part.strip()
        if len(p) >= 12:
            windows.append(p[:1800])
    # Also include sliding 2-sentence windows for rules split across adjacent sentences
    for i in range(len(parts) - 1):
        combined = f"{parts[i].strip()} {parts[i + 1].strip()}".strip()
        if 20 <= len(combined) <= 1800:
            windows.append(combined)
    return windows or ([clean[:1800]] if len(clean) >= 10 else [])


def _match_quote_for_criterion(criterion: ee.Criterion, windows: List[str]) -> Optional[str]:
    best_quote: Optional[str] = None
    best_score = -10**9
    desc_words = {
        w for w in re.findall(r"[a-z0-9]+", (criterion.description or "").casefold())
        if len(w) >= 3 and w not in {"must", "the", "and", "for", "with", "from", "are", "you"}
    }
    for win in windows:
        ok, _ = evidence.verify_rule_against_passage(criterion, win)
        if not ok:
            continue
        wf = win.casefold()
        overlap = sum(1 for w in desc_words if w in wf)
        # Prefer concise, directly aligned sentences
        score = overlap * 10 - (len(win) // 120)
        if score > best_score:
            best_score = score
            best_quote = win
    return best_quote


def _match_quote_for_document(doc_req: ee.DocumentRequirement, windows: List[str]) -> Optional[str]:
    tokens = [
        w for w in re.findall(r"[a-z0-9]+", (doc_req.doc_name or "").casefold())
        if len(w) >= 3 and w not in {"card", "copy", "proof", "mandatory", "essential"}
    ]
    for win in windows:
        wf = win.casefold()
        if doc_req.doc_name.casefold() in wf:
            return win
        if tokens and all(t in wf for t in tokens[:2]):
            return win
    return None


class AutoRulePublisher:
    """Validates pending schemes against official sources and promotes verified rules."""

    def __init__(
        self,
        collection: Any,
        *,
        min_confidence: float = 0.72,
        source_fetcher: Optional[Callable[[str], Dict[Any, str]]] = None,
        valid_days: int = 180,
    ) -> None:
        self.collection = collection
        self.min_confidence = min_confidence
        self.source_fetcher = source_fetcher or evidence.text_of
        self.valid_days = valid_days

    def _pick_source_urls(self, doc: Dict[str, Any]) -> List[str]:
        urls = list(candidate_links({"data": doc.get("data") or {}, "source_url": doc.get("source_url")}))
        src = public_url(doc.get("source_url"))
        if src and src not in urls:
            urls.insert(0, src)
        # Never feed multi-scheme portal directory lists into single-scheme omitted-condition checks
        return [u for u in urls if u not in DIRECTORIES]

    def verify_and_publish_one(self, doc: Dict[str, Any]) -> Tuple[bool, List[str]]:
        """Attempt strict machine verification & publication for a single pending record."""
        key = doc.get("scheme_key") or "unknown"
        rules_raw = doc.get("structured_rules")
        if not isinstance(rules_raw, dict):
            return False, ["Missing structured_rules"]

        try:
            rules = ee.StructuredSchemeRules.model_validate(rules_raw)
        except Exception as exc:
            return False, [f"Invalid structured_rules: {exc}"]

        all_criteria = list(evidence.criteria(rules.root_group))
        if not all_criteria:
            return False, ["No structured eligibility conditions extracted"]
        if any(not c.is_clear for c in all_criteria):
            return False, ["Contains unclear criteria requiring review or reprocessing"]

        meta = rules.extraction_metadata
        conf = float(meta.confidence_score if meta else 0.0)
        if conf < self.min_confidence:
            return False, [f"Confidence score {conf:.2f} below auto-publish threshold {self.min_confidence:.2f}"]

        urls = self._pick_source_urls(doc)
        if not urls:
            return False, ["No direct official HTTPS government URL (.gov.in/.nic.in excluding myScheme) found"]

        fetched_pages: Dict[str, Dict[Any, str]] = {}
        fetch_errors: List[str] = []
        for url in urls[:3]:
            try:
                pages = self.source_fetcher(url)
                if pages:
                    fetched_pages[url] = pages
                    break
            except Exception as exc:
                fetch_errors.append(f"{url}: {type(exc).__name__}")

        if not fetched_pages:
            return False, fetch_errors or ["Official source fetch returned empty"]

        target_url, page_map = next(iter(fetched_pages.items()))
        authority = (urlsplit(target_url).hostname or "gov.in").lower()
        ref_id = f"AUTO-V{int(doc.get('revision') or 0) + 1}"
        valid_until = (date.today() + timedelta(days=self.valid_days)).isoformat()
        title = (doc.get("name") or (doc.get("data") or {}).get("title") or key)[:240]

        grouped_passages: Dict[Tuple[Any, str], Dict[str, Any]] = {}
        missing: List[str] = []

        for page_num, page_text in sorted(page_map.items(), key=lambda kv: (kv[0] or 0)):
            windows = _sentence_windows(page_text)
            for crit in all_criteria:
                if any(crit.rule_id in g["rule_ids"] for g in grouped_passages.values()):
                    continue
                q = _match_quote_for_criterion(crit, windows)
                if q:
                    entry = grouped_passages.setdefault(
                        (page_num, q),
                        {
                            "url": target_url,
                            "title": title,
                            "authority": authority,
                            "reference": ref_id,
                            "section": f"Machine-Verified {crit.condition_type.value.title()} Rule",
                            "page": page_num if isinstance(page_num, int) and page_num >= 1 else None,
                            "quote": q,
                            "valid_until": valid_until,
                            "rule_ids": [],
                            "documents": [],
                        },
                    )
                    entry["rule_ids"].append(crit.rule_id)

            for dreq in rules.required_documents:
                if any(dreq.doc_name in g["documents"] for g in grouped_passages.values()):
                    continue
                q = _match_quote_for_document(dreq, windows)
                if q:
                    entry = grouped_passages.setdefault(
                        (page_num, q),
                        {
                            "url": target_url,
                            "title": title,
                            "authority": authority,
                            "reference": ref_id,
                            "section": "Machine-Verified Document Requirements",
                            "page": page_num if isinstance(page_num, int) and page_num >= 1 else None,
                            "quote": q,
                            "valid_until": valid_until,
                            "rule_ids": [],
                            "documents": [],
                        },
                    )
                    entry["documents"].append(dreq.doc_name)

        covered_rules = {rid for g in grouped_passages.values() for rid in g["rule_ids"]}
        covered_docs = {dn for g in grouped_passages.values() for dn in g["documents"]}
        for crit in all_criteria:
            if crit.rule_id not in covered_rules:
                missing.append(f"Rule '{crit.rule_id}' not verified in {target_url}")
        for dreq in rules.required_documents:
            if dreq.doc_name not in covered_docs:
                missing.append(f"Document '{dreq.doc_name}' not verified in {target_url}")
        if missing:
            return False, missing

        passages = [evidence.Passage.model_validate(g) for g in grouped_passages.values()]
        full_source_text = "\n".join(str(v) for v in page_map.values())
        ok_sem, sem_errors = evidence.verify_scheme_rules_semantically(rules, passages, source_text=full_source_text)
        if not ok_sem:
            return False, sem_errors

        now = datetime.now(timezone.utc)
        version = int(doc.get("revision") or 0) + 1
        rules.rule_version = version
        rules.approval_status = ee.ApprovalStatus.APPROVED
        rules.approved_by = "machine-verifier-v1"
        rules.approved_at = now
        rules.approval_notes = "Auto-verified against live official source quotations and semantic rule check"
        rules.source_url = target_url
        rules.last_verified_at = now

        citations: List[Dict[str, Any]] = []
        for p in passages:
            page_txt = page_map.get(p.page, "")
            if " ".join(p.quote.split()) not in " ".join(page_txt.split()):
                return False, ["Internal quote alignment check failed"]
            citations.append(
                dict(
                    p.model_dump(mode="json"),
                    scheme_key=key,
                    state=doc.get("state"),
                    rule_version=version,
                    content_hash=doc.get("content_hash"),
                    retrieved_at=now.isoformat(),
                    page_hash=hashlib.sha256(page_txt.encode("utf-8")).hexdigest(),
                )
            )

        fields = {
            "approval_status": ee.ApprovalStatus.APPROVED.value,
            "structured_rules": rules.model_dump(mode="json"),
            "revision": version,
            "published": True,
            "citations": citations,
            "source_url": target_url,
            "is_active": rules.is_active,
            "application_status": rules.application_status.value,
            "published_at": now,
            "last_verified_at": now,
            "updated_at": now,
            "evidence_conflict": False,
            "evidence_unavailable": False,
            "auto_verify_status": "verified_published",
            "auto_verify_errors": [],
        }
        event = {
            "action": "auto_approve",
            "reviewer": "machine-verifier-v1",
            "at": now,
            "revision": version,
            "source_url": target_url,
        }
        res = self.collection.update_one(
            {
                "_id": doc["_id"],
                "revision": doc.get("revision"),
                "content_hash": doc.get("content_hash"),
                "published": {"$ne": True},
            },
            {"$set": fields, "$unset": {"listing": ""}, "$push": {"history": event}},
        )
        if not res.matched_count:
            return False, ["Concurrent modification blocked atomic auto-publication"]
        return True, []

    def run_batch(self, limit: int = 0, batch_size: int = 50) -> Dict[str, Any]:
        """
        Fairly process all due pending schemes using compound (attempts, _id) keyset pagination
        so no record can be skipped regardless of retry count or _id ordering.
        limit=0 processes all currently due candidates across batches.
        """
        now = datetime.now(timezone.utc)
        base_query = {
            "published": {"$ne": True},
            "is_active": {"$ne": False},
            "approval_status": "pending_review",
            "evidence_conflict": {"$ne": True},
            "$or": [
                {"auto_verify_next_retry_at": None},
                {"auto_verify_next_retry_at": {"$exists": False}},
                {"auto_verify_next_retry_at": {"$lte": now}},
            ],
        }
        published_keys: List[str] = []
        skipped_reasons: Dict[str, List[str]] = {}
        checked = 0
        has_cursor = False
        last_attempts: Optional[int] = None
        last_seen_id = None

        while True:
            clauses: List[Dict[str, Any]] = [base_query]
            if has_cursor:
                if last_attempts is None:
                    clauses.append(
                        {
                            "$or": [
                                {"auto_verify_attempts": None, "_id": {"$gt": last_seen_id}},
                                {"auto_verify_attempts": {"$gte": 0}},
                            ]
                        }
                    )
                else:
                    clauses.append(
                        {
                            "$or": [
                                {"auto_verify_attempts": {"$gt": last_attempts}},
                                {"auto_verify_attempts": last_attempts, "_id": {"$gt": last_seen_id}},
                            ]
                        }
                    )
            page_query = base_query if len(clauses) == 1 else {"$and": clauses}
            page_limit = batch_size if limit <= 0 else min(batch_size, max(0, limit - checked))
            if limit > 0 and page_limit <= 0:
                break
            candidates = list(
                self.collection.find(page_query, {"history": 0})
                .sort([("auto_verify_attempts", 1), ("_id", 1)])
                .limit(page_limit)
            )
            if not candidates:
                break
            for doc in candidates:
                step_now = datetime.now(timezone.utc)
                has_cursor = True
                raw_att = doc.get("auto_verify_attempts")
                last_attempts = int(raw_att) if isinstance(raw_att, int) and not isinstance(raw_att, bool) else None
                last_seen_id = doc["_id"]
                checked += 1
                ok, errors = self.verify_and_publish_one(doc)
                key = doc.get("scheme_key") or "unknown"
                if ok:
                    published_keys.append(key)
                else:
                    attempts = int(doc.get("auto_verify_attempts") or 0) + 1
                    backoff_mins = min(24 * 60, 30 * (2 ** min(attempts - 1, 5)))
                    skipped_reasons[key] = errors[:3]
                    self.collection.update_one(
                        {"_id": doc["_id"], "published": {"$ne": True}},
                        {
                            "$set": {
                                "auto_verify_status": "unverified_retained",
                                "auto_verify_errors": errors[:5],
                                "auto_verify_attempts": attempts,
                                "last_auto_verify_at": step_now,
                                "auto_verify_next_retry_at": step_now + timedelta(minutes=backoff_mins),
                                "updated_at": step_now,
                            }
                        },
                    )
            if len(candidates) < page_limit:
                break
        return {
            "checked": checked,
            "auto_published": len(published_keys),
            "published_keys": published_keys,
            "retained_pending": len(skipped_reasons),
            "reasons": skipped_reasons,
        }


if __name__ == "__main__":
    import json
    import os
    from database import db

    col = db[os.getenv("SCHEMES_COLLECTION", "schemes")]
    summary = AutoRulePublisher(col).run_batch(limit=int(os.getenv("AUTO_PUBLISH_LIMIT", "100")))
    print(json.dumps(summary, indent=2, ensure_ascii=False))
