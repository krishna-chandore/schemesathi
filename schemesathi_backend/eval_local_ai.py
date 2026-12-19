"""Repeatable evaluation suite comparing baseline vs upgraded local RAG retrieval.

Measures retrieval accuracy, citation correctness, unsupported abstention rate,
false-answer rate, response latency, and actual local AI model availability
across 66 questions in 6 Indian languages (en, hi, mr, bn, gu, ta).
"""

from __future__ import annotations

import json
import os
import statistics
import time
from pathlib import Path

import evidence


def _baseline_score_citation(question: str, citation: dict) -> float:
    """Reproduces the prior lexical+concept scoring WITHOUT intent-evidence gate or scheme isolation."""
    q_raw, q_stems, q_concepts = evidence._tokens_and_concepts(question)
    if not q_raw and not q_concepts:
        return 0.0
    quote = str(citation.get("quote") or "")
    header = f"{citation.get('title', '')} {citation.get('section', '')}"
    c_raw, c_stems, c_concepts = evidence._tokens_and_concepts(quote)
    h_raw, h_stems, h_concepts = evidence._tokens_and_concepts(header)
    direct_stem_hits = len(q_stems & c_stems)
    header_stem_hits = len(q_stems & h_stems)
    matched_concepts = q_concepts & (c_concepts | h_concepts)
    concept_hits = len(matched_concepts)
    if direct_stem_hits == 0 and concept_hits == 0:
        return 0.0
    concept_density = sum(
        1 for w in (c_raw | h_raw) if any(mc in evidence._TERM_TO_CONCEPT.get(w, ()) for mc in matched_concepts)
    )
    score = (
        (direct_stem_hits * 2.0)
        + (concept_hits * 1.5)
        + (min(6, concept_density) * 0.6)
        + (header_stem_hits * 0.5)
    )
    q_ng = evidence._char_ngrams(question)
    c_ng = evidence._char_ngrams(quote)
    if q_ng and c_ng:
        score += len(q_ng & c_ng) / len(q_ng | c_ng)
    return score


def baseline_answer(question: str, citations: list[dict]) -> dict:
    if not citations:
        return {"answer": None, "citation": None, "mode": "unavailable"}
    scored = [(round(_baseline_score_citation(question, c), 4), idx, c) for idx, c in enumerate(citations)]
    candidates = [item for item in scored if item[0] > 0]
    if not candidates:
        return {"answer": None, "citation": None, "mode": "unavailable"}
    best_score, _, best = max(candidates, key=lambda x: x[0])
    return {"answer": best["quote"], "citation": best, "mode": "excerpt", "score": best_score}


def run_evaluation(dataset_path: Path | None = None) -> dict:
    path = dataset_path or Path(__file__).with_name("ai_eval_dataset.json")
    payload = json.loads(path.read_text(encoding="utf-8"))
    schemes = payload["schemes"]
    cases = payload["cases"]

    seq_dir = os.getenv("LOCAL_MODEL_DIR", "").strip()
    emb_dir = os.getenv("LOCAL_EMBEDDING_DIR", "").strip()
    loaded = evidence.preload_local_models()

    results = {"baseline": [], "improved": []}
    latencies = {"baseline_ms": [], "improved_ms": []}

    for mode_name in ("baseline", "improved"):
        if mode_name == "improved":
            evidence.clear_evidence_cache()
        for case in cases:
            scheme_obj = schemes[case["scheme"]]
            citations = [] if case.get("empty_citations") else list(scheme_obj["citations"])
            target_scheme = case.get("isolate_scheme") or case["scheme"]
            t0 = time.perf_counter()
            if mode_name == "baseline":
                res = baseline_answer(case["question"], citations)
            else:
                res = evidence.answer(
                    case["question"],
                    citations,
                    scheme_key=target_scheme,
                    rule_version=scheme_obj["rule_version"],
                )
            elapsed_ms = (time.perf_counter() - t0) * 1000.0
            latencies[f"{mode_name}_ms"].append(elapsed_ms)

            is_unavail = res.get("mode") == "unavailable" or res.get("answer") is None
            got_ref = (res.get("citation") or {}).get("reference")
            if case["expected_mode"] == "unavailable":
                correct = is_unavail
            else:
                correct = (not is_unavail) and (got_ref == case["expected_ref"])
            results[mode_name].append({
                "id": case["id"],
                "lang": case["lang"],
                "category": case["category"],
                "expected_mode": case["expected_mode"],
                "expected_ref": case["expected_ref"],
                "actual_mode": res.get("mode"),
                "actual_ref": got_ref,
                "correct": correct,
                "false_positive": case["expected_mode"] == "unavailable" and not is_unavail,
                "wrong_citation": case["expected_mode"] == "answered" and not is_unavail and got_ref != case["expected_ref"],
            })

    summary = {
        "total_cases": len(cases),
        "local_models": {
            "seq2seq_dir": seq_dir or None,
            "seq2seq_loaded": loaded["seq2seq"],
            "embedding_dir": emb_dir or None,
            "embedding_loaded": loaded["embeddings"],
        },
    }
    for mode_name in ("baseline", "improved"):
        rows = results[mode_name]
        answerable = [r for r in rows if r["expected_mode"] == "answered"]
        abstentions = [r for r in rows if r["expected_mode"] == "unavailable"]
        lats = latencies[f"{mode_name}_ms"]
        by_lang = {}
        for lang in sorted({r["lang"] for r in rows}):
            lrows = [r for r in rows if r["lang"] == lang]
            by_lang[lang] = {
                "total": len(lrows),
                "correct": sum(1 for r in lrows if r["correct"]),
            }
        summary[mode_name] = {
            "overall_correct": sum(1 for r in rows if r["correct"]),
            "overall_accuracy": round(sum(1 for r in rows if r["correct"]) / len(rows), 4),
            "answerable_total": len(answerable),
            "citation_correct": sum(1 for r in answerable if r["correct"]),
            "citation_accuracy": round(sum(1 for r in answerable if r["correct"]) / len(answerable), 4),
            "abstention_total": len(abstentions),
            "abstention_correct": sum(1 for r in abstentions if r["correct"]),
            "abstention_rate": round(sum(1 for r in abstentions if r["correct"]) / len(abstentions), 4),
            "incorrect_answers": sum(1 for r in rows if not r["correct"] and r["actual_mode"] != "unavailable"),
            "incorrect_answer_rate": round(sum(1 for r in rows if not r["correct"] and r["actual_mode"] != "unavailable") / len(rows), 4),
            "avg_latency_ms": round(statistics.mean(lats), 2),
            "p95_latency_ms": round(sorted(lats)[int(0.95 * (len(lats) - 1))], 2),
            "by_language": by_lang,
            "failures": [r for r in rows if not r["correct"]],
        }
    return summary


if __name__ == "__main__":
    report = run_evaluation()
    print(json.dumps(report, indent=2, ensure_ascii=False))
