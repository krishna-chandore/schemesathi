"""Local AI tests, kept apart: mocked tests always run, real-weights tests report SKIPPED when weights are absent."""
import importlib.util
import os
from pathlib import Path

import pytest

from eligibility import eligibility_engine as ee
import evidence
from test_field_aware_verification import attempt, col  # noqa: F401  (fixtures/helpers)

URL = "https://schemes.mp.gov.in/fixture"
SOURCE = "Permanent residents of Madhya Pradesh are eligible to apply under this scheme."


def hallucinating_qa(context, question):
    """A model that invents thresholds and conditions that the official text never states."""
    return "Maximum age 25. Annual income below Rs 50,000. Applicant must be a widow with 100% disability."


def test_hallucinated_thresholds_never_reach_a_published_rule(col):  # noqa: F811
    rules = ee.StructuredRuleExtractor.extract_from_scheme(
        "k", "Fixture Scheme", "Madhya Pradesh", SOURCE, "", source_url=URL, use_local_llm=True, local_llm_qa=hallucinating_qa)
    ok, errors, doc = attempt(col, SOURCE, rules)
    published = [c for c in evidence.criteria(ee.StructuredSchemeRules.model_validate(doc["structured_rules"]).root_group)] if ok else []
    invented = {25.0, 50000.0, 100.0}
    assert not any((c.min_value in invented) or (c.max_value in invented) for c in published)
    if not ok:
        assert doc["published"] is False and doc["approval_status"] == "pending_review"


def test_model_answers_cannot_override_a_deterministic_rule_failure(col):  # noqa: F811
    from auto_publisher import AutoRulePublisher
    yes_man = lambda context, question: "NONE"   # an auditor that claims everything is covered
    src = "Applicants aged at least 18 years are eligible. Income tax payers are not eligible."
    rules = ee.StructuredRuleExtractor.extract_from_scheme("k", "Fixture Scheme", "Madhya Pradesh", src, "", source_url=URL, use_local_llm=False)
    pub_ok, errors, doc = attempt(col, src, rules)
    assert not pub_ok and doc["published"] is False          # deterministic check blocks it...
    ok, problems = evidence.verify_scheme_rules_semantically(
        rules, [evidence.Passage(url=URL, title="T", authority="A", reference="v", section="s", quote=src,
                                 valid_until="2099-01-01", rule_ids=[c.rule_id for c in evidence.criteria(rules.root_group)])],
        source_text=src, qa_fn=yes_man)
    assert not ok and problems                                # ...regardless of what the model says


WEIGHTS = os.getenv("LOCAL_MODEL_DIR", "").strip()
HAS_TORCH = importlib.util.find_spec("torch") is not None and importlib.util.find_spec("transformers") is not None
needs_weights = pytest.mark.skipif(
    not (WEIGHTS and Path(WEIGHTS).exists() and HAS_TORCH),
    reason="real local model unavailable: set LOCAL_MODEL_DIR to FLAN-T5 weights and install requirements-local.txt")


@pytest.mark.real_model
@needs_weights
def test_real_model_answers_with_a_verbatim_span_of_the_reviewed_quote():
    quote = "Applicants must be at least 18 years of age. The scheme provides a benefit of Rs 5,000 per month."
    citation = dict(quote=quote, url=URL, title="T", authority="A", reference="v", section="s", page=None, rule_ids=[], documents=[])
    out = evidence.answer("What is the minimum age?", [citation])
    assert out["answer"] == quote                       # the full reviewed quotation is always preserved
    if out.get("highlight"):
        assert out["highlight"] in quote


@pytest.mark.real_model
@needs_weights
def test_real_model_extraction_never_invents_a_threshold():
    from auto_publisher import default_local_qa
    qa = default_local_qa()
    assert qa is not None
    rules = ee.StructuredRuleExtractor.extract_from_scheme("k", "Fixture Scheme", "Madhya Pradesh", SOURCE, "",
                                                           source_url=URL, use_local_llm=True, local_llm_qa=qa)
    assert not any(c.min_value is not None or c.max_value is not None for c in evidence.criteria(rules.root_group))
