"""Regression tests for confirmed false-positive rule verification (no database needed)."""
import pytest

import evidence
from eligibility.eligibility_engine import ConditionGroup, Criterion, StructuredSchemeRules


def crit(rule_id, kind, field, desc, **kw):
    return Criterion(rule_id=rule_id, condition_type=kind, field_name=field, description=desc, **kw)


def rules_of(*criteria):
    return StructuredSchemeRules(scheme_key="fixture", root_group=ConditionGroup(conditions=list(criteria)))


def passage(quote, rule_ids):
    return evidence.Passage(url="https://example.gov.in/s", title="T", authority="A", reference="v1",
                            section="2", quote=quote, valid_until="2099-01-01", rule_ids=rule_ids)


def run(source, *criteria):
    rules = rules_of(*criteria)
    ps = [passage(source, [c.rule_id for c in criteria])]
    return evidence.verify_scheme_rules_semantically(rules, ps, source_text=source)


AGE_MIN_18 = lambda: crit("age", "age", "dob", "Age must be at least 18 years", min_value=18)


# CASE 1: "below 18" extracted as "minimum age 18" (inverted comparison direction)
def test_case1_below_18_is_not_minimum_18():
    ok, errors = run("Applicants must be below 18 years of age.", AGE_MIN_18())
    assert not ok and errors


@pytest.mark.parametrize("text", [
    "Applicants must be under 18 years of age.", "Applicants must be less than 18 years of age.",
    "Applicants must not exceed 18 years of age.", "Applicants must be up to 18 years of age.",
    "Applicant's age should not be more than 18 years.", "Maximum age is 18 years.",
])
def test_upper_bound_wording_never_grounds_a_minimum(text):
    assert not run(text, AGE_MIN_18())[0]


# CASE 2: income tax payers excluded, extraction only has age (plural "payers")
def test_case2_income_tax_payers_exclusion_omitted():
    ok, errors = run("Applicants must be at least 18 years of age. Income tax payers are not eligible.", AGE_MIN_18())
    assert not ok and any("income_tax" in e for e in errors)


# CASE 3: 40% disability requirement omitted
@pytest.mark.parametrize("extra", [
    "Applicants must have at least 40% disability.",
    "Applicants must have a disability of 40% or more.",
    "Applicant must be a person with 40 per cent disability.",
])
def test_case3_disability_threshold_omitted(extra):
    ok, errors = run("Applicants must be at least 18 years of age. " + extra, AGE_MIN_18())
    assert not ok and any("disab" in e for e in errors)


# Correct extractions must still verify (no loss of valid publication)
def test_faithful_extractions_still_pass():
    assert run("Applicants must be at least 18 years of age.", AGE_MIN_18())[0]
    assert run("Applicants must be above 18 years of age.",
               crit("age", "age", "dob", "Age above 18", min_value=18, min_exclusive=True))[0]
    assert run("Applicants must be below 18 years of age.",
               crit("age", "age", "dob", "Age below 18", max_value=18, max_exclusive=True))[0]
    assert run("Applicants must be aged between 18 and 40 years.",
               crit("age", "age", "dob", "Age 18 to 40", min_value=18, max_value=40))[0]


def test_every_listed_boundary_phrase_matches_its_operator():
    cases = [("below 18", dict(max_value=18, max_exclusive=True), True),
             ("up to 18", dict(max_value=18), True),
             ("up to 18", dict(max_value=18, max_exclusive=True), False),
             ("above 18", dict(min_value=18, min_exclusive=True), True),
             ("above 18", dict(min_value=18), False),
             ("at least 18", dict(min_value=18), True),
             ("at least 18", dict(min_value=18, min_exclusive=True), False),
             ("below 18", dict(min_value=18), False),
             ("at least 18", dict(max_value=18), False)]
    for phrase, kw, expected in cases:
        c = crit("age", "age", "dob", "Age rule", **kw)
        got = evidence.verify_rule_against_passage(c, f"Applicants must be {phrase} years of age.")[0]
        assert got is expected, (phrase, kw)
