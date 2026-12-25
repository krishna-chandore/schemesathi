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

from eligibility import eligibility_engine as ee
import evidence
import source_requirements as sr
from official_sources import candidate_links, public_url
from state_directories import DIRECTORIES


# Bump whenever the semantic verifier becomes stricter; audit_published_rules.py reports older records.
VERIFIER_VERSION = 3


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
        if re.search(r"(?i)\b(?:rni\s+no|series\s+i+\s+no|g-2/rnp|gr/rnp|official\s+gazette|published\s+by\s+authority|governor\s+of|by\s+order\s+and\s+in\s+the\s+name)\b", win):
            continue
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


def default_local_qa() -> Optional[Callable[[str, str], str]]:
    """Return an offline local FLAN-T5 QA callable when LOCAL_MODEL_DIR is configured."""
    import os
    seq_dir = os.getenv("LOCAL_MODEL_DIR", "").strip()
    if not seq_dir or not os.path.isdir(seq_dir):
        return None

    def _qa(context: str, question: str) -> str:
        answers, _ = ee.StructuredRuleExtractor._run_local_llm_qa({"q": question}, context)
        return answers.get("q", "")

    return _qa


class AutoRulePublisher:
    """Validates pending schemes against official sources and promotes verified rules."""

    def __init__(
        self,
        collection: Any,
        *,
        min_confidence: float = 0.72,
        source_fetcher: Optional[Callable[[str], Dict[Any, str]]] = None,
        directory_fetcher: Optional[Callable[[str], Dict[str, Any]]] = None,
        qa_fn: Optional[Callable[[str, str], str]] = None,
        valid_days: int = 180,
        host_failure_limit: int = 2,
    ) -> None:
        self.collection = collection
        self.min_confidence = min_confidence
        self.source_fetcher = source_fetcher or evidence.text_of
        self.require_title_match = source_fetcher is None
        self.directory_fetcher = directory_fetcher
        self.qa_fn = qa_fn
        self.valid_days = valid_days
        self.host_failure_limit = max(1, host_failure_limit)
        self._dir_index: Dict[str, List[Tuple[str, str]]] = {}
        self._host_failures: Dict[str, int] = {}
        self._fetch_cache: Dict[str, Dict[Any, str]] = {}

    @staticmethod
    def _title_tokens(title: str) -> set[str]:
        stop = {
            "scheme", "schemes", "yojana", "yojna", "programme", "program", "project",
            "state", "central", "sector", "sponsored", "national", "government",
            "india", "indian", "for", "the", "and", "under", "with", "from", "ministry",
            "department", "guidelines", "details", "portal",
        }
        return {
            w for w in re.findall(r"[a-z0-9]+", (title or "").casefold())
            if len(w) >= 3 and w not in stop
        }

    @classmethod
    def _page_belongs_to_scheme(cls, title: str, page_text: str) -> bool:
        tokens = cls._title_tokens(title)
        if not tokens:
            return len((title or "").strip()) >= 8 and (title or "").casefold() in (page_text or "").casefold()
        pf = (page_text or "").casefold()
        hits = sum(1 for t in tokens if re.search(r"\b" + re.escape(t) + r"\b", pf))
        return hits >= min(len(tokens), 2) and (hits / len(tokens)) >= 0.5

    def _load_directory_links(self, jurisdiction: str) -> List[Tuple[str, str]]:
        key = (jurisdiction or "").strip().casefold()
        if not key:
            return []
        if key in self._dir_index:
            return self._dir_index[key]
        items: List[Tuple[str, str]] = []
        seen_urls: set[str] = set()
        fetcher = self.directory_fetcher
        if fetcher is None:
            from official_sources import Host
            def _fetch_dir(u: str) -> Dict[str, Any]:
                return Host(urlsplit(u).hostname or "").read(u)
            fetcher = _fetch_dir
        for dir_url, scope in DIRECTORIES.items():
            if scope.casefold() != key:
                continue
            try:
                page = fetcher(dir_url)
            except Exception:
                continue
            for name, target, tag in (page or {}).get("entries") or []:
                if tag != "a" or not target or target in DIRECTORIES or target in seen_urls:
                    continue
                clean = public_url(target)
                if not clean or len(name or "") < 10:
                    continue
                seen_urls.add(clean)
                items.append((name.strip(), clean))
        self._dir_index[key] = items
        return items

    def _discover_source_urls(self, doc: Dict[str, Any], *, skip_direct: bool = False) -> List[str]:
        if not skip_direct:
            urls = self._pick_source_urls(doc)
            if urls:
                return urls
        title = (doc.get("name") or (doc.get("data") or {}).get("title") or "").strip()
        target_tokens = self._title_tokens(title)
        if len(target_tokens) < 2:
            return []
        state = (doc.get("state") or "").strip()
        level = ((doc.get("data") or {}).get("level") or "").strip().casefold()
        scopes = [state] if state else []
        if "central" in level or state.casefold() in ("central", "all india", "national"):
            scopes.append("Central")
            scopes.append("National directory")
        scored: List[Tuple[float, str]] = []
        for scope in dict.fromkeys(scopes):
            for entry_title, entry_url in self._load_directory_links(scope):
                cand_tokens = self._title_tokens(entry_title)
                if not cand_tokens:
                    continue
                overlap = len(target_tokens & cand_tokens)
                if overlap < 2:
                    continue
                containment = overlap / len(target_tokens)
                jaccard = overlap / len(target_tokens | cand_tokens)
                if containment >= 0.7 or jaccard >= 0.6:
                    scored.append((jaccard + containment, entry_url))
        scored.sort(key=lambda pair: pair[0], reverse=True)
        return [u for _, u in scored[:3]]

    def _pick_source_urls(self, doc: Dict[str, Any]) -> List[str]:
        urls = list(candidate_links({"data": doc.get("data") or {}, "source_url": doc.get("source_url")}))
        src = public_url(doc.get("source_url"))
        if src and src not in urls:
            urls.insert(0, src)
        # Never feed multi-scheme portal directory lists into single-scheme omitted-condition checks.
        filtered = [u for u in urls if u not in DIRECTORIES]
        # Prefer PDF guidelines first, then deep scheme pages, then root homepages last.
        def _url_rank(u: str) -> Tuple[int, int]:
            path = (urlsplit(u).path or "/").lower()
            if path.endswith(".pdf"):
                return (0, -len(path))
            depth = path.count("/")
            if depth >= 2 and len(path) > 12:
                return (1, -len(path))
            return (2, -len(path))
        return sorted(filtered, key=_url_rank)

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

        direct_urls = self._pick_source_urls(doc)
        candidate_pairs: List[Tuple[str, bool]] = [(u, False) for u in direct_urls[:3]]
        if not candidate_pairs:
            candidate_pairs = [(u, True) for u in self._discover_source_urls(doc, skip_direct=True)]
        if not candidate_pairs:
            return False, ["No direct official HTTPS government URL (.gov.in/.nic.in excluding myScheme) found"]

        title_check = (doc.get("name") or (doc.get("data") or {}).get("title") or "").strip()
        fetched_pages: Dict[str, Dict[Any, str]] = {}
        fetch_errors: List[str] = []

        def _try_pairs(pairs: List[Tuple[str, bool]]) -> None:
            for url, is_dir_discovered in pairs:
                host = (urlsplit(url).hostname or "").lower()
                if self._host_failures.get(host, 0) >= self.host_failure_limit:
                    fetch_errors.append(f"host_temporarily_unreachable:{host}")
                    continue
                if url in self._fetch_cache:
                    pages = self._fetch_cache[url]
                else:
                    try:
                        pages = self.source_fetcher(url)
                        if pages:
                            self._fetch_cache[url] = pages
                    except Exception as exc:
                        ename = type(exc).__name__
                        emsg = str(exc)
                        if ename in ("URLError", "TimeoutError", "OSError", "ConnectionError") or "DNS unavailable" in emsg:
                            self._host_failures[host] = self._host_failures.get(host, 0) + 1
                        fetch_errors.append(f"{url}: {ename}")
                        continue
                if pages:
                    joined = "\n".join(str(v) for v in pages.values())
                    if (is_dir_discovered or self.require_title_match) and title_check and not self._page_belongs_to_scheme(title_check, joined):
                        fetch_errors.append(f"{url}: scheme_title_mismatch")
                        continue
                    fetched_pages[url] = pages
                    break

        _try_pairs(candidate_pairs)
        # If every direct URL failed, automatically fall back to official directory discovery.
        if not fetched_pages and direct_urls:
            alt_urls = [u for u in self._discover_source_urls(doc, skip_direct=True) if u not in direct_urls]
            if alt_urls:
                _try_pairs([(u, True) for u in alt_urls[:2]])

        if not fetched_pages:
            return False, fetch_errors or ["Official source fetch returned empty"]

        target_url, page_map = next(iter(fetched_pages.items()))
        # On multi-page PDFs (e.g. Gazette compilations), scope verification strictly to pages mentioning this scheme.
        if len(page_map) >= 4 and title_check:
            matched_pages = {
                pn: txt for pn, txt in page_map.items()
                if self._page_belongs_to_scheme(title_check, str(txt))
            }
            if matched_pages:
                # Include immediate continuation page (pn+1) for rules spanning a page break.
                expanded = dict(matched_pages)
                for pn in list(matched_pages):
                    if isinstance(pn, int) and (pn + 1) in page_map and (pn + 1) not in expanded:
                        expanded[pn + 1] = page_map[pn + 1]
                page_map = expanded
        authority = (urlsplit(target_url).hostname or "gov.in").lower()
        ref_id = f"AUTO-V{int(doc.get('revision') or 0) + 1}"
        valid_until = (date.today() + timedelta(days=self.valid_days)).isoformat()
        title = (doc.get("name") or (doc.get("data") or {}).get("title") or key)[:240]

        def _collect_passages(cur_rules: ee.StructuredSchemeRules) -> Tuple[Dict[Tuple[Any, str], Dict[str, Any]], List[str]]:
            cur_criteria = list(evidence.criteria(cur_rules.root_group))
            gp: Dict[Tuple[Any, str], Dict[str, Any]] = {}
            miss: List[str] = []
            for page_num, page_text in sorted(page_map.items(), key=lambda kv: (kv[0] or 0)):
                windows = _sentence_windows(page_text)
                for crit in cur_criteria:
                    if any(crit.rule_id in g["rule_ids"] for g in gp.values()):
                        continue
                    q = _match_quote_for_criterion(crit, windows)
                    if q:
                        entry = gp.setdefault(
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

                for dreq in cur_rules.required_documents:
                    dn_clean = re.sub(r"^[#*\s]+|[#*\s]+$", "", dreq.doc_name or "").strip(" .,-():*#")
                    if re.match(r"(?i)^(?:documents?\s+required(?:\s+at\s+(?:the\s+)?application\s+stage)?|required\s+documents?|supporting\s+documents?|list\s+of\s+documents?)$", dn_clean):
                        continue
                    if any(dreq.doc_name in g["documents"] for g in gp.values()):
                        continue
                    q = _match_quote_for_document(dreq, windows)
                    if q:
                        entry = gp.setdefault(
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
            cov_r = {rid for g in gp.values() for rid in g["rule_ids"]}
            cov_d = {dn for g in gp.values() for dn in g["documents"]}
            for crit in cur_criteria:
                if crit.rule_id not in cov_r:
                    miss.append(f"Rule '{crit.rule_id}' not verified in {target_url}")
            for dreq in cur_rules.required_documents:
                dn_clean = re.sub(r"^[#*\s]+|[#*\s]+$", "", dreq.doc_name or "").strip(" .,-():*#")
                if re.match(r"(?i)^(?:documents?\s+required(?:\s+at\s+(?:the\s+)?application\s+stage)?|required\s+documents?|supporting\s+documents?|list\s+of\s+documents?)$", dn_clean):
                    continue
                if dreq.doc_name not in cov_d:
                    miss.append(f"Document '{dreq.doc_name}' not verified in {target_url}")
            return gp, miss

        grouped_passages, missing = _collect_passages(rules)
        if missing:
            # If the fetched official page itself clearly describes this scheme, attempt grounded in-memory re-extraction once.
            full_page_txt = "\n".join(str(v) for v in page_map.values())
            if len(full_page_txt) >= 80 and (not title_check or self._page_belongs_to_scheme(title_check, full_page_txt)):
                m_elig = re.search(r"(?is)(?:eligibility|who can apply|eligible candidates?)[:\s\-]+(.{40,2000})", full_page_txt)
                m_doc = re.search(r"(?is)(?:documents? required|required documents?)[:\s\-]+(.{20,800})", full_page_txt)
                if m_elig:
                    re_rules = ee.StructuredRuleExtractor.extract_from_scheme(
                        scheme_key=key,
                        name=title,
                        state=doc.get("state"),
                        raw_eligibility=m_elig.group(1),
                        raw_documents=m_doc.group(1) if m_doc else "",
                        source_url=target_url,
                        use_local_llm=bool(self.qa_fn),
                        local_llm_qa=self.qa_fn,
                        auto_approve=False,
                    )
                    re_crit = list(evidence.criteria(re_rules.root_group))
                    re_conf = float(re_rules.extraction_metadata.confidence_score if re_rules.extraction_metadata else 0.0)
                    if re_crit and all(c.is_clear for c in re_crit) and re_conf >= self.min_confidence:
                        re_gp, re_miss = _collect_passages(re_rules)
                        if not re_miss:
                            rules = re_rules
                            grouped_passages = re_gp
                            missing = []
        if missing:
            return False, missing

        # Check for official withdrawal/cancellation/superseding notice before accepting any rules
        full_source_text = "\n".join(str(v) for v in page_map.values())
        withdrawn_notice = sr.detect_withdrawal_or_superseding(full_source_text)
        if withdrawn_notice:
            return False, [f"scheme_withdrawn: official source states scheme or criteria withdrawn/superseded ('{withdrawn_notice}')"]

        # Drop markdown heading / generic header artifacts from required_documents so coverage stays exact.
        heading_re = re.compile(r"(?i)^(?:documents?\s+required(?:\s+at\s+(?:the\s+)?application\s+stage)?|required\s+documents?|supporting\s+documents?|list\s+of\s+documents?)$")
        rules = rules.model_copy(
            update={
                "required_documents": [
                    d for d in rules.required_documents
                    if not heading_re.match(re.sub(r"^[#*\s]+|[#*\s]+$", "", d.doc_name or "").strip(" .,-():*#"))
                ]
            }
        )
        passages = [evidence.Passage.model_validate(g) for g in grouped_passages.values()]
        ok_sem, sem_errors = evidence.verify_scheme_rules_semantically(
            rules, passages, source_text=full_source_text, qa_fn=self.qa_fn
        )
        if not ok_sem:
            return False, sem_errors

        now = datetime.now(timezone.utc)
        version = int(doc.get("revision") or 0) + 1
        rules.rule_version = version
        rules.approval_status = ee.ApprovalStatus.APPROVED
        rules.approved_by = f"machine-verifier-v{VERIFIER_VERSION}"
        rules.approved_at = now
        rules.approval_notes = "Auto-verified against live official source quotations and bidirectional semantic check"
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
            "verification_level": "machine_validated",
            "approval_source": f"machine-verifier-v{VERIFIER_VERSION}",
            "verifier_version": VERIFIER_VERSION,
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
            "reviewer": f"machine-verifier-v{VERIFIER_VERSION}",
            "verifier_version": VERIFIER_VERSION,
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

    def run_batch(
        self,
        limit: int = 0,
        batch_size: int = 50,
        *,
        prioritize_direct_links: bool = True,
        state: Optional[str] = None,
    ) -> Dict[str, Any]:
        """
        Fairly process due pending schemes using compound (attempts, _id) keyset pagination
        so no record can be skipped regardless of retry count or _id ordering.
        When prioritize_direct_links is True, pending schemes carrying direct official
        .gov.in/.nic.in URLs are evaluated first before directory-discovery-only entries.
        """
        now = datetime.now(timezone.utc)
        base_query: Dict[str, Any] = {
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
        if state:
            base_query["state"] = state
        published_keys: List[str] = []
        skipped_reasons: Dict[str, List[str]] = {}
        checked = 0
        passes: List[Dict[str, Any]] = [base_query]
        if prioritize_direct_links:
            pdf_match = {
                "$or": [
                    {"data.official_link": {"$regex": r"^https://(?:[a-z0-9-]+\.)+(?:gov|nic)\.in/.*\.pdf(?:\?|$)", "$options": "i"}},
                    {"data.apply_link": {"$regex": r"^https://(?:[a-z0-9-]+\.)+(?:gov|nic)\.in/.*\.pdf(?:\?|$)", "$options": "i"}},
                    {"source_url": {"$regex": r"^https://(?!.*myscheme\.gov\.in)(?:[a-z0-9-]+\.)+(?:gov|nic)\.in/.*\.pdf(?:\?|$)", "$options": "i"}},
                ]
            }
            deep_match = {
                "$or": [
                    {"data.official_link": {"$regex": r"^https://(?:[a-z0-9-]+\.)+(?:gov|nic)\.in/[^/]+/[^/]+", "$options": "i"}},
                    {"data.apply_link": {"$regex": r"^https://(?:[a-z0-9-]+\.)+(?:gov|nic)\.in/[^/]+/[^/]+", "$options": "i"}},
                    {"source_url": {"$regex": r"^https://(?!.*myscheme\.gov\.in)(?:[a-z0-9-]+\.)+(?:gov|nic)\.in/[^/]+/[^/]+", "$options": "i"}},
                ]
            }
            passes = [
                {"$and": [base_query, pdf_match]},
                {"$and": [base_query, deep_match, {"$nor": [pdf_match]}]},
                {"$and": [base_query, {"$nor": [pdf_match, deep_match]}]},
            ]

        for pass_base in passes:
            has_cursor = False
            last_attempts: Optional[int] = None
            last_seen_id = None
            while True:
                if limit > 0 and checked >= limit:
                    break
                clauses: List[Dict[str, Any]] = [pass_base]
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
                page_query = pass_base if len(clauses) == 1 else {"$and": clauses}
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
                        is_withdrawn = any(e.startswith("scheme_withdrawn:") for e in errors)
                        is_conflict = any(e.startswith(("polarity_mismatch:", "subject_mismatch:", "unsupported_addition:", "logical_grouping:")) for e in errors)
                        status_tag = "expired_or_withdrawn" if is_withdrawn else ("evidence_conflict" if is_conflict else "unverified_retained")
                        self.collection.update_one(
                            {"_id": doc["_id"], "published": {"$ne": True}},
                            {
                                "$set": {
                                    "auto_verify_status": status_tag,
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
            "dead_hosts_skipped": sorted(h for h, cnt in self._host_failures.items() if cnt >= self.host_failure_limit),
        }


if __name__ == "__main__":
    import json
    import os
    from database import db

    col = db[os.getenv("SCHEMES_COLLECTION", "schemes")]
    qa = default_local_qa()
    summary = AutoRulePublisher(col, qa_fn=qa).run_batch(limit=int(os.getenv("AUTO_PUBLISH_LIMIT", "100")))
    print(json.dumps(summary, indent=2, ensure_ascii=False))
