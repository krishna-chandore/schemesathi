"""Field-aware verification, omitted conditions and automatic publication safety.

Unit tests need no database. The publication workflow tests use the isolated test MongoDB from conftest.py
and synthetic official-source fixtures (no network).
"""
from datetime import datetime, timezone
from uuid import uuid4

import pytest

from eligibility import eligibility_engine as ee
import evidence
import source_requirements as sr
from eligibility.eligibility_engine import ConditionGroup, Criterion, StructuredSchemeRules


def crit(rid, kind, field, desc="rule", **kw):
    return Criterion(rule_id=rid, condition_type=kind, field_name=field, description=desc, **kw)


def rules_of(*criteria, operator="AND"):
    return StructuredSchemeRules(scheme_key="fx", root_group=ConditionGroup(operator=operator, conditions=list(criteria)))


def passage(quote, rule_ids):
    return evidence.Passage(url="https://example.gov.in/s", title="T", authority="A", reference="v1", section="2",
                            quote=quote, valid_until="2099-01-01", rule_ids=rule_ids)


def check(source, *criteria, operator="AND"):
    rules = rules_of(*criteria, operator=operator)
    return evidence.verify_scheme_rules_semantically(rules, [passage(source, [c.rule_id for c in criteria])], source_text=source)


AGE = lambda **kw: crit("age", "age", "dob", **kw)
INC = lambda **kw: crit("inc", "income", "annual_income", **kw)
PWD = lambda **kw: crit("pwd", "disability", "disability_percentage", **kw)
MP = lambda: crit("st", "state", "state", allowed_values=["Madhya Pradesh"])


# ---- 1. numbers belong to fields ------------------------------------------------------------
BOTH = "Applicants must be at least 18 years of age and must have at least 40% disability."


def test_minimum_age_40_is_rejected_when_40_is_the_disability_percentage():
    ok, reason = evidence.verify_rule_against_passage(AGE(min_value=40), BOTH)
    assert not ok and "disability" in reason
    assert evidence.verify_rule_against_passage(AGE(min_value=18), BOTH)[0]
    assert evidence.verify_rule_against_passage(PWD(min_value=40), BOTH)[0]
    assert not evidence.verify_rule_against_passage(PWD(min_value=18), BOTH)[0]


def test_both_conditions_required_for_publication():
    assert not check(BOTH, AGE(min_value=18))[0]                     # disability omitted
    assert not check(BOTH, AGE(min_value=40), PWD(min_value=40))[0]  # wrong field value
    assert check(BOTH, AGE(min_value=18), PWD(min_value=40))[0]


@pytest.mark.parametrize("text,field,value", [
    ("Household size must not exceed 5 members.", "household_size", 5),
    ("Landholding up to 2 hectares.", "land_area", 2),
    ("At least 5 years of experience is required.", "experience_years", 5),
    ("Resident for at least 15 years in the state.", "residence_years", 15),
    ("Minimum 60% marks in the last examination.", "marks_pct", 60),
])
def test_other_numeric_fields_are_distinguished(text, field, value):
    facts = [f for f in sr.parse_numeric_facts(text) if f.value == value]
    assert facts and facts[0].field == field
    # a rule bound on the wrong field never grounds on this number
    assert not evidence.verify_rule_against_passage(AGE(min_value=value), text)[0]


# ---- 2. omitted conditions ------------------------------------------------------------------
def test_missing_maximum_age_when_a_range_is_stated():
    src = "Applicants must be aged between 18 and 40 years."
    ok, errors = check(src, AGE(min_value=18))
    assert not ok and any("maximum age" in e for e in errors)
    assert check(src, AGE(min_value=18, max_value=40))[0]


def test_madhya_pradesh_residence_restriction_cannot_be_dropped():
    src = "Permanent residents of Madhya Pradesh aged at least 18 years are eligible."
    ok, errors = check(src, AGE(min_value=18))
    assert not ok and any("Madhya Pradesh" in e for e in errors)
    assert check(src, AGE(min_value=18), MP())[0]
    other = crit("st", "state", "state", allowed_values=["Bihar"])
    assert not check(src, AGE(min_value=18), other)[0]


def test_hundred_percent_disability_cannot_be_dropped():
    src = "Applicants must have 100% disability."
    assert not check(src, AGE(min_value=18))[0]
    ok, errors = check(src, PWD(min_value=100))
    assert ok, errors
    assert not check(src, PWD(min_value=40))[0]


VEHICLE_SRC = "Applicants aged at least 18 years are eligible. Persons owning a four-wheeler are not eligible."


def test_vehicle_ownership_exclusion_cannot_be_dropped():
    ok, errors = check(VEHICLE_SRC, AGE(min_value=18))
    assert not ok and any("vehicle" in e for e in errors)
    own = crit("veh", "custom", "owns_four_wheeler", "Owns a four-wheeler", excluded_values=["Yes"])
    ok, errors = check(VEHICLE_SRC, AGE(min_value=18), own)
    assert ok, errors


def test_a_description_is_never_proof_of_implementation():
    sneaky = crit("misc", "custom", "other_condition", "Income tax payers and four-wheeler owners are excluded")
    src = "Applicants aged at least 18 years are eligible. Income tax payers are not eligible."
    ok, errors = check(src, AGE(min_value=18), sneaky)
    assert not ok and any("income_tax" in e for e in errors)


def test_restriction_omitted_when_another_condition_is_present():
    src = "Residents of Madhya Pradesh with annual income up to Rs 2,50,000 and aged at least 18 years."
    assert not check(src, AGE(min_value=18), INC(max_value=250000))[0]          # state omitted
    assert not check(src, MP(), INC(max_value=250000))[0]                       # age omitted
    assert check(src, MP(), AGE(min_value=18), INC(max_value=250000))[0]


def test_relaxation_or_exception_requires_review():
    src = "Applicants must be at most 40 years of age (relaxable by 5 years for SC/ST candidates)."
    ok, errors = check(src, AGE(max_value=40))
    assert not ok and any("exception" in e for e in errors)


def test_mandatory_condition_inside_an_or_group_is_rejected():
    src = "Applicants must be aged at least 18 years. Annual income must not exceed Rs 2,50,000."
    rules = StructuredSchemeRules(scheme_key="fx", root_group=ConditionGroup(operator="AND", conditions=[
        crit("age", "age", "dob", min_value=18)], subgroups=[ConditionGroup(operator="OR", conditions=[
            crit("inc", "income", "annual_income", max_value=250000), crit("x", "custom", "caste_group", "any", allowed_values=["x"])])]))
    ps = [passage(src, ["age", "inc", "x"])]
    ok, errors = evidence.verify_scheme_rules_semantically(rules, ps, source_text=src)
    assert not ok and any("logical_grouping" in e or "x:" in e for e in errors)


# ---- 3. natural-language comparison wording -------------------------------------------------
PHRASES = [  # phrase, correct bound, wrong bounds
    ("at least 18 years of age", dict(min_value=18), [dict(min_value=18, min_exclusive=True), dict(max_value=18)]),
    ("18 years of age or above", dict(min_value=18), [dict(min_value=18, min_exclusive=True), dict(max_value=18)]),
    ("above 18 years of age", dict(min_value=18, min_exclusive=True), [dict(min_value=18)]),
    ("below 40 years of age", dict(max_value=40, max_exclusive=True), [dict(max_value=40), dict(min_value=40)]),
    ("under 40 years of age", dict(max_value=40, max_exclusive=True), [dict(max_value=40)]),
    ("up to 40 years of age", dict(max_value=40), [dict(max_value=40, max_exclusive=True)]),
    ("not exceeding 40 years of age", dict(max_value=40), [dict(max_value=40, max_exclusive=True), dict(min_value=40)]),
    ("aged above 18 and below 40 years", dict(min_value=18, min_exclusive=True, max_value=40, max_exclusive=True),
     [dict(min_value=18, max_value=40)]),
    ("aged at least 18 but under 40 years", dict(min_value=18, max_value=40, max_exclusive=True),
     [dict(min_value=18, max_value=40), dict(min_value=40, max_value=18)]),
]


@pytest.mark.parametrize("phrase,good,bad", PHRASES)
def test_age_wording(phrase, good, bad):
    src = f"Applicants must be {phrase}."
    assert check(src, AGE(**good))[0], phrase
    for wrong in bad:
        assert not check(src, AGE(**wrong))[0], (phrase, wrong)


@pytest.mark.parametrize("phrase", ["Annual income must not exceed ₹2,50,000", "Annual income not exceeding ₹2,50,000",
                                    "Annual income should not be more than Rs. 2.5 lakh", "Annual income up to Rs 2,50,000"])
def test_income_wording_is_inclusive(phrase):
    assert check(phrase + ".", INC(max_value=250000))[0], phrase
    assert not check(phrase + ".", INC(max_value=250000, max_exclusive=True))[0], phrase
    assert not check(phrase + ".", INC(min_value=250000))[0], phrase


def test_income_below_is_exclusive_and_monthly_never_grounds_annual():
    assert check("Annual income below Rs 2,50,000.", INC(max_value=250000, max_exclusive=True))[0]
    assert not check("Annual income below Rs 2,50,000.", INC(max_value=250000))[0]
    assert not check("Monthly income must not exceed Rs 15,000 per month.", INC(max_value=15000))[0]
    assert not check("Annual income must not exceed Rs 2,50,000.", INC(max_value=2500))[0]


def test_negation_wording():
    assert check("Age must be not less than 18 years.", AGE(min_value=18))[0]
    assert check("Age should not be more than 40 years.", AGE(max_value=40))[0]
    assert not check("Age should not be more than 40 years.", AGE(min_value=40))[0]


# ---- 4. extraction -> automatic publication workflows ----------------------------------------
GOOD_SRC = ("Permanent residents of Madhya Pradesh aged between 18 and 40 years with annual family income up to "
            "Rs 2,50,000 are eligible. Required documents: Aadhaar Card.")
URL = "https://schemes.mp.gov.in/fixture"


@pytest.fixture
def col():
    from database import db
    c = db["test_fieldaware_" + uuid4().hex[:8]]
    yield c
    c.drop()


def attempt(col, source, rules):
    from auto_publisher import AutoRulePublisher
    key = "fx_" + uuid4().hex[:6]
    rules = rules.model_copy(update={"scheme_key": key, "source_url": URL,
                                     "extraction_metadata": ee.ExtractionMetadata(confidence_score=0.96)})
    col.insert_one({"scheme_key": key, "name": "Fixture Scheme", "state": "Madhya Pradesh", "is_active": True,
                    "published": False, "approval_status": "pending_review", "source_url": URL, "content_hash": "h",
                    "revision": 0, "data": {"title": "Fixture Scheme", "official_link": URL},
                    "structured_rules": rules.model_dump(mode="json")})
    pub = AutoRulePublisher(col, source_fetcher=lambda u: {None: source})
    ok, errors = pub.verify_and_publish_one(col.find_one({"scheme_key": key}))
    return ok, errors, col.find_one({"scheme_key": key})


def extracted(source, docs="Aadhaar Card"):
    return ee.StructuredRuleExtractor.extract_from_scheme("k", "Fixture Scheme", "Madhya Pradesh", source, docs,
                                                          source_url=URL, use_local_llm=False)


def test_faithful_extraction_is_published_and_marked_machine_validated(col):
    ok, errors, doc = attempt(col, GOOD_SRC, extracted(GOOD_SRC))
    assert ok, errors
    assert doc["published"] is True and doc["verification_level"] == "machine_validated"
    assert doc["approval_source"].startswith("machine-verifier") and doc["structured_rules"]["approved_by"].startswith("machine-verifier")


def drop(rules, *rule_id_fragments):
    kept = [c for c in rules.root_group.conditions if not any(f in c.rule_id for f in rule_id_fragments)]
    return rules.model_copy(update={"root_group": rules.root_group.model_copy(update={"conditions": kept})})


def edit(rules, fragment, **changes):
    conds = [c.model_copy(update=changes) if fragment in c.rule_id else c for c in rules.root_group.conditions]
    return rules.model_copy(update={"root_group": rules.root_group.model_copy(update={"conditions": conds})})


@pytest.mark.parametrize("mutate", [
    lambda r: drop(r, "_state_"),                                # residence restriction omitted
    lambda r: edit(r, "_age_", max_value=None),                  # maximum age omitted
    lambda r: edit(r, "_age_", min_value=40.0, max_value=None),  # value from another field
    lambda r: edit(r, "_age_", max_value=40.0, max_exclusive=True),  # boundary flipped
    lambda r: drop(r, "_income_"),                               # income limit omitted
    lambda r: edit(r, "_income_", max_value=25000.0),            # hallucinated threshold
])
def test_incorrect_rules_never_reach_publication(col, mutate):
    ok, errors, doc = attempt(col, GOOD_SRC, mutate(extracted(GOOD_SRC)))
    assert not ok and errors
    assert doc["published"] is False and doc["approval_status"] == "pending_review" and not doc.get("citations")


def test_disability_and_vehicle_sources_stay_pending_unless_fully_extracted(col):
    src = ("Residents of Madhya Pradesh aged at least 18 years with at least 40% disability are eligible. "
           "Persons owning a four-wheeler are not eligible.")
    ok, errors, doc = attempt(col, src, extracted(src, docs=""))     # extractor does not capture the vehicle exclusion
    assert not ok and any("vehicle" in e for e in errors) and doc["published"] is False
    full = extracted(src, docs="")
    veh = crit("veh", "custom", "owns_four_wheeler", "Owns a four-wheeler", excluded_values=["Yes"])
    full = full.model_copy(update={"root_group": full.root_group.model_copy(update={"conditions": [*full.root_group.conditions, veh]})})
    ok, errors, doc = attempt(col, src, full)
    assert ok, errors
    assert doc["published"] is True


def test_contradictory_sources_are_not_published(col):
    src = GOOD_SRC + " Applicants must be at most 30 years of age."
    ok, errors, doc = attempt(col, src, extracted(GOOD_SRC))
    assert not ok and doc["published"] is False


# ---- 5. read-only audit of already published records ------------------------------------------
def _published(col, source, rules, **extra):
    attempt_key = "pub_" + uuid4().hex[:6]
    passages = [{"url": URL, "title": "T", "authority": "a", "reference": "v1", "section": "2", "quote": source,
                 "valid_until": "2099-01-01", "rule_ids": [c.rule_id for c in rules.root_group.conditions], "documents": []}]
    col.insert_one({"scheme_key": attempt_key, "name": "Audit Fixture", "state": "Madhya Pradesh", "published": True,
                    "structured_rules": rules.model_dump(mode="json"), "citations": passages, **extra})
    return attempt_key


def test_audit_flags_weak_published_rules_without_changing_the_database(col):
    import audit_published_rules as audit
    good = _published(col, GOOD_SRC, extracted(GOOD_SRC, docs=""), verification_level="machine_validated", verifier_version=2)
    weak_rules = rules_of(AGE(min_value=18))
    weak_src = "Applicants must be at least 18 years of age. Income tax payers are not eligible."
    weak = _published(col, weak_src, weak_rules, verification_level="machine_validated", approval_source="machine-verifier-v1")
    human = _published(col, weak_src, weak_rules, verification_level="human_reviewed")
    before = list(col.find({}).sort("scheme_key", 1))
    report = audit.audit(col)
    assert col.count_documents({}) == 3 and list(col.find({}).sort("scheme_key", 1)) == before   # strictly read-only
    failed = {r["scheme_key"]: r for r in report["failures"]}
    assert good not in failed and weak in failed and human in failed
    assert failed[weak]["provenance"] == "machine_validated" and "older" in failed[weak]["note"]
    assert failed[human]["provenance"] == "human_reviewed"
    only_machine = audit.audit(col, level="machine")
    assert only_machine["audited"] == 2 and only_machine["failed"] == 1


def test_auto_published_records_carry_the_verifier_version(col):
    ok, errors, doc = attempt(col, GOOD_SRC, extracted(GOOD_SRC))
    assert ok, errors
    assert doc["verifier_version"] >= 2 and doc["verification_level"] == "machine_validated"
