"""Read-only audit of published scheme rules against the current verifier.

Never writes to the database: it only runs ``find`` and prints a JSON report. Records are grouped by
provenance (machine validated vs human reviewed) so a stricter verifier can be applied to old records
without altering or unpublishing anything. Exit status 1 means at least one record fails the audit.

In ``--live`` mode, this audit:
1. Fetches the current official source URLs (read-only HTTP GET).
2. Distinguishes temporary source unavailability from confirmed official withdrawal.
3. Confirms the fetched content still belongs to the same scheme.
4. Reconstructs fresh supporting passages from the CURRENT live source (never relying on stored quotes).
5. Revalidates every stored rule condition against the current live passages.
6. Diffs old vs current parsed requirements (added, removed, changed thresholds, deadline changes).

    python audit_published_rules.py                  # stored citations only (no network)
    python audit_published_rules.py --live           # re-fetch official pages (HTTP GET only)
    python audit_published_rules.py --level machine  # only machine-validated records
"""
import argparse
import json
import os
import re
import sys

import auto_publisher
from eligibility import eligibility_engine as ee
import evidence
import source_requirements as sr


def provenance(doc, rules):
    level = doc.get("verification_level")
    if not level:
        machine = (
            str(doc.get("approval_source") or "").startswith("machine-verifier")
            or str(getattr(rules, "approved_by", None) or "").startswith("machine-verifier")
        )
        level = "machine_validated" if machine else "human_reviewed"
    return level


def _req_signature(r: sr.Requirement) -> str:
    if r.field in sr.ELIGIBILITY_FIELDS:
        return f"{r.field}:{r.operator}:{r.exclusive}:{r.value}:{r.period or ''}:{r.subject or ''}"
    if r.allowed_values:
        return f"{r.field}:{r.polarity}:allow={','.join(sorted(r.allowed_values))}"
    if r.excluded_values:
        return f"{r.field}:{r.polarity}:excl={','.join(sorted(r.excluded_values))}"
    return f"{r.field}:{r.polarity}:{r.operator}"


def _diff_requirements(old_source: str, live_source: str, rules: ee.StructuredSchemeRules) -> dict:
    old_reqs = [r for r in sr.parse_requirements(old_source) if r.mandatory and r.field not in ("citizenship",)]
    cur_reqs = [r for r in sr.parse_requirements(live_source) if r.mandatory and r.field not in ("citizenship",)]
    old_map = {_req_signature(r): r for r in old_reqs}
    cur_map = {_req_signature(r): r for r in cur_reqs}
    added = sorted(set(cur_map) - set(old_map))
    removed = sorted(set(old_map) - set(cur_map))

    changed_thresholds = []
    old_by_field_op = {(r.field, r.operator): r for r in old_reqs if r.field in sr.ELIGIBILITY_FIELDS and r.value is not None}
    for r in cur_reqs:
        if r.field in sr.ELIGIBILITY_FIELDS and r.value is not None:
            prev = old_by_field_op.get((r.field, r.operator))
            if prev is not None and (prev.value != r.value or prev.exclusive != r.exclusive):
                changed_thresholds.append(f"{r.field} ({r.operator}): {prev.value} -> {r.value}")

    _, old_end, old_exp = ee.StructuredRuleExtractor._extract_dates(old_source)
    _, live_end, live_exp = ee.StructuredRuleExtractor._extract_dates(live_source)
    deadline_changes = []
    if live_end and live_end != (rules.application_end_date or old_end):
        deadline_changes.append(f"application_end_date: {rules.application_end_date or old_end} -> {live_end}")
    if live_exp and live_exp != (rules.official_expiry_date or old_exp):
        deadline_changes.append(f"official_expiry_date: {rules.official_expiry_date or old_exp} -> {live_exp}")

    return {
        "added_conditions": added,
        "removed_conditions": removed,
        "changed_thresholds": changed_thresholds,
        "deadline_changes": deadline_changes,
    }


def _reconstruct_live_passages(doc, rules, passages, page_maps: dict) -> tuple[list[evidence.Passage], list[str]]:
    """Rebuild Passage objects strictly from live fetched pages — never copying stored quotes."""
    all_criteria = list(evidence.criteria(rules.root_group))
    live_passages: list[evidence.Passage] = []
    missing: list[str] = []
    grouped: dict[tuple[str, object, str], dict] = {}
    ref_template = passages[0] if passages else None
    valid_until = ref_template.valid_until if ref_template else None
    title = doc.get("name") or (ref_template.title if ref_template else doc.get("scheme_key") or "Scheme")
    urls = list(dict.fromkeys(p.url for p in passages))

    for url in urls:
        pmap = page_maps.get(url) or {}
        for page_num, page_text in sorted(pmap.items(), key=lambda kv: (kv[0] or 0)):
            windows = auto_publisher._sentence_windows(str(page_text))
            for crit in all_criteria:
                if any(crit.rule_id in g["rule_ids"] for g in grouped.values()):
                    continue
                q = auto_publisher._match_quote_for_criterion(crit, windows)
                if q:
                    entry = grouped.setdefault(
                        (url, page_num, q),
                        {
                            "url": url,
                            "title": title[:250],
                            "authority": (ref_template.authority if ref_template else "official"),
                            "reference": f"LIVE-AUDIT-{rules.rule_version}",
                            "section": f"Live Revalidated {crit.condition_type.value.title()} Rule",
                            "page": page_num if isinstance(page_num, int) and page_num >= 1 else None,
                            "quote": q,
                            "valid_until": valid_until,
                            "rule_ids": [],
                            "documents": [],
                        },
                    )
                    entry["rule_ids"].append(crit.rule_id)

            for dreq in rules.required_documents:
                if any(dreq.doc_name in g["documents"] for g in grouped.values()):
                    continue
                q = auto_publisher._match_quote_for_document(dreq, windows)
                if q:
                    entry = grouped.setdefault(
                        (url, page_num, q),
                        {
                            "url": url,
                            "title": title[:250],
                            "authority": (ref_template.authority if ref_template else "official"),
                            "reference": f"LIVE-AUDIT-{rules.rule_version}",
                            "section": "Live Revalidated Document Requirement",
                            "page": page_num if isinstance(page_num, int) and page_num >= 1 else None,
                            "quote": q,
                            "valid_until": valid_until,
                            "rule_ids": [],
                            "documents": [],
                        },
                    )
                    entry["documents"].append(dreq.doc_name)

    covered_r = {rid for g in grouped.values() for rid in g["rule_ids"]}
    for crit in all_criteria:
        if crit.rule_id not in covered_r:
            missing.append(f"live_rule_unsupported: '{crit.rule_id}' has no supporting passage in current official source")
    covered_d = {dn for g in grouped.values() for dn in g["documents"]}
    for dreq in rules.required_documents:
        if dreq.doc_name not in covered_d:
            missing.append(f"live_document_unsupported: '{dreq.doc_name}' absent from current official source")

    for entry in grouped.values():
        live_passages.append(evidence.Passage.model_validate(entry))
    return live_passages, missing


def audit_record(doc, live=False, fetch=None):
    """Return the audit result for one published record. Pure: no database access."""
    key = doc.get("scheme_key")
    out = {"scheme_key": key, "name": doc.get("name"), "state": doc.get("state")}
    try:
        rules = ee.StructuredSchemeRules.model_validate(doc.get("structured_rules") or {})
        passages = [evidence.Passage.model_validate(c) for c in doc.get("citations", [])]
    except Exception as exc:  # noqa: BLE001
        return {**out, "provenance": "unknown", "status": "unreadable", "passed": False,
                "errors": [f"unreadable record: {type(exc).__name__}"]}
    out["provenance"] = provenance(doc, rules)
    out["verifier_version"] = doc.get("verifier_version")
    old_source = "\n".join(dict.fromkeys(p.quote for p in passages))

    if out["provenance"] == "machine_validated" and (doc.get("verifier_version") or 1) < auto_publisher.VERIFIER_VERSION:
        out["note"] = "published under an older, weaker verifier"

    if not live:
        ok, problems = evidence.verify_scheme_rules_semantically(rules, passages, source_text=old_source)
        status = "withdrawn" if any(p.startswith("scheme_withdrawn:") for p in problems) else ("passed" if ok else "failed")
        return {**out, "status": status, "passed": ok, "errors": problems}

    # --- LIVE MODE: never fall back to stored quotations ---
    errors: list[str] = []
    page_maps: dict = {}
    try:
        fetch = fetch or evidence.text_of
        for p in passages:
            if p.url not in page_maps:
                fetched = fetch(p.url)
                if not fetched or not any(str(v).strip() for v in fetched.values()):
                    return {**out, "status": "evidence_unavailable", "passed": False,
                            "errors": [f"live_source_empty: {p.url} returned empty content"]}
                page_maps[p.url] = fetched
    except Exception as exc:  # noqa: BLE001
        return {**out, "status": "evidence_unavailable", "passed": False,
                "errors": [f"live_source_unavailable: {type(exc).__name__}"]}

    live_source = "\n".join(str(v) for pm in page_maps.values() for v in pm.values()).strip()
    if not live_source:
        return {**out, "status": "evidence_unavailable", "passed": False,
                "errors": ["live_source_empty: fetched content is blank"]}

    # 1. Confirm scheme identity on the live page when title is meaningful
    title = (doc.get("name") or (doc.get("data") or {}).get("title") or "").strip()
    if title and not auto_publisher.AutoRulePublisher._page_belongs_to_scheme(title, live_source):
        return {**out, "status": "evidence_conflict", "passed": False,
                "errors": [f"live_scheme_mismatch: fetched page does not match scheme title '{title}'"]}

    # 2. Check confirmed official withdrawal / cancellation / superseding notice
    withdrawn = sr.detect_withdrawal_or_superseding(live_source)
    if withdrawn:
        return {
            **out,
            "status": "withdrawn",
            "passed": False,
            "errors": [f"scheme_withdrawn: official source states scheme or criteria withdrawn/superseded ('{withdrawn}')"],
            "diff": _diff_requirements(old_source, live_source, rules),
        }

    # 3. Diff old vs current requirements
    diff = _diff_requirements(old_source, live_source, rules)
    out["diff"] = diff

    # 4. Reconstruct current supporting passages from live content ONLY
    live_passages, missing_live = _reconstruct_live_passages(doc, rules, passages, page_maps)
    errors.extend(missing_live)

    # 5. Revalidate rules against CURRENT live passages and CURRENT full text
    if live_passages and not missing_live:
        ok, problems = evidence.verify_scheme_rules_semantically(rules, live_passages, source_text=live_source)
        errors.extend(problems)
    else:
        ok = False
        # Still report omitted/changed rules from current source
        errors.extend(sr.omitted_requirements(rules, live_source))

    errors = list(dict.fromkeys(errors))
    passed = ok and not errors
    status = "passed" if passed else ("evidence_conflict" if (diff["added_conditions"] or diff["removed_conditions"] or diff["changed_thresholds"] or diff["deadline_changes"]) else "failed")
    return {**out, "status": status, "passed": passed, "errors": errors}


def audit(collection, level="all", live=False, limit=0, fetch=None):
    query = {"published": True, "structured_rules": {"$exists": True}}
    cursor = collection.find(query, {"history": 0})
    if limit:
        cursor = cursor.limit(limit)
    results = []
    for doc in cursor:
        result = audit_record(doc, live=live, fetch=fetch)
        if level == "all" or result["provenance"].startswith(level):
            results.append(result)
    failed = [r for r in results if not r["passed"]]
    return {
        "audited": len(results),
        "passed": len(results) - len(failed),
        "failed": len(failed),
        "by_provenance": {p: sum(1 for r in results if r["provenance"] == p) for p in sorted({r["provenance"] for r in results})},
        "by_status": {s: sum(1 for r in results if r.get("status") == s) for s in sorted({r.get("status", "unknown") for r in results})},
        "failures": failed,
    }


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("--level", choices=("all", "machine", "human"), default="all")
    parser.add_argument("--live", action="store_true", help="re-fetch official pages (read-only HTTP GET)")
    parser.add_argument("--limit", type=int, default=0)
    args = parser.parse_args()
    from database import db
    report = audit(db[os.getenv("SCHEMES_COLLECTION", "schemes")], args.level, args.live, args.limit)
    print(json.dumps(report, indent=2, default=str, ensure_ascii=False))
    sys.exit(1 if report["failed"] else 0)
