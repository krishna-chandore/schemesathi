"""Comprehensive regression, workflow, truth-table, and differential mutation tests.

Covers all 10 confirmed independent-review failures plus:
- End-to-end extraction -> semantic verification -> citizen evaluation (no DB required)
- Centralized state normalization (all 28 states + 8 UTs, MP/M.P., multilingual, 'up to' guard)
- Centralized occupation/category normalization (agricultural_worker != farmer, registration separate)
- Polarity & negation truth tables (vehicle, govt employee, income tax, existing beneficiary)
- Income subject separation (personal vs household), income ranges (never midpoint), student question
- Source-aware OR / AND / nested logical verification with truth-table checks
- Live evidence audit revalidation (reconstructs live passages, detects withdrawal & requirement diffs)
- Differential/mutation fuzzing across categorical, state, polarity, income subject, and OR-group rules
"""
from __future__ import annotations

import random
from datetime import date, timedelta

import pytest

import audit_published_rules as audit
import auto_publisher
import categories as cat
from eligibility import eligibility_engine as ee
import evidence
import indian_states as ist
import source_requirements as sr
from eligibility.eligibility_engine import ApprovalStatus, CitizenProfile, ConditionGroup, Criterion, EligibilityEngine, EvaluationStatus, RuleOperator, StructuredSchemeRules

URL = "https://schemes.mp.gov.in/fixture"
ENGINE = EligibilityEngine()
CITIZEN_RJ_EMPLOYED_25 = CitizenProfile(age=25, occupation="Employed", state="Rajasthan", annual_income=200000)


def crit(rid, kind, field, desc="rule", **kw):
    return Criterion(rule_id=rid, condition_type=kind, field_name=field, description=desc, **kw)


def verify_src(src, *criteria, operator="AND", root=None):
    rg = root or ConditionGroup(operator=operator, conditions=list(criteria))
    rules = StructuredSchemeRules(scheme_key="fx", approval_status=ApprovalStatus.APPROVED, root_group=rg)
    rids = [c.rule_id for c in evidence.criteria(rg)]
    ps = [evidence.Passage(url=URL, title="Fixture Scheme", authority="mp.gov.in", reference="v1",
                           section="Eligibility", quote=src, valid_until=(date.today() + timedelta(days=30)).isoformat(),
                           rule_ids=rids)]
    ok, errs = evidence.verify_scheme_rules_semantically(rules, ps, source_text=src)
    return ok, errs, rules


def publish_in_memory(src, rules, title="Fixture Scheme"):
    """Simulate AutoRulePublisher using an in-memory collection matching Mongo semantics."""
    class _Res:
        matched_count = 1
    class _MemCol:
        def __init__(self, doc):
            self.doc = doc
        def update_one(self, flt, ops):
            if self.doc.get("published") is True:
                r = _Res(); r.matched_count = 0; return r
            for k, v in (ops.get("$set") or {}).items():
                self.doc[k] = v
            return _Res()
    doc = {
        "_id": "m1", "scheme_key": rules.scheme_key, "name": title, "state": "Madhya Pradesh",
        "is_active": True, "published": False, "approval_status": "pending_review",
        "source_url": URL, "content_hash": "h1", "revision": 0,
        "data": {"title": title, "official_link": URL},
        "structured_rules": rules.model_dump(mode="json"),
    }
    col = _MemCol(doc)
    pub = auto_publisher.AutoRulePublisher(col, source_fetcher=lambda u: {None: src})
    ok, errs = pub.verify_and_publish_one(doc)
    return ok, errs, doc


AGE18 = lambda: crit("age", "age", "dob", "At least 18 years", min_value=18)


# --------------------------------------------------------------------------- #
# 1. All 10 confirmed failure regressions (isolated verifier + full workflow)
# --------------------------------------------------------------------------- #
@pytest.mark.parametrize("name,src,expected_hint", [
    ("farmers_only", "Applicants must be at least 18 years of age. Only farmers are eligible.", "farmer"),
    ("students_only", "Applicants must be at least 18 years of age. Only students are eligible.", "student"),
    ("unemployed_only", "Applicants must be at least 18 years of age. Applicants must be unemployed.", "unemployed"),
    ("mp_only", "Applicants must be at least 18 years of age. Only residents of MP are eligible.", "Madhya Pradesh"),
])
def test_confirmed_cases_1_to_4_age_only_rule_blocked_and_full_pipeline_correct(name, src, expected_hint):
    # A. Age-only rule MUST be rejected by semantic verifier
    ok, errs, _ = verify_src(src, AGE18())
    assert not ok, f"{name}: age-only rule should be rejected"
    assert any(expected_hint.casefold() in e.casefold() for e in errs), (name, errs)

    # B. Auto-publisher MUST NOT publish the incomplete age-only rule (even at confidence 1.0!)
    bad_rules = StructuredSchemeRules(
        scheme_key=f"bad_{name}",
        root_group=ConditionGroup(conditions=[AGE18()]),
        extraction_metadata=ee.ExtractionMetadata(confidence_score=1.0),
    )
    pub_ok, pub_errs, doc = publish_in_memory(src, bad_rules)
    assert not pub_ok and doc["published"] is False, (name, pub_errs)

    # C. Full extraction -> auto-publish -> citizen evaluation pipeline
    ext = ee.StructuredRuleExtractor.extract_from_scheme(
        f"ok_{name}", "Fixture Scheme", "Central", src, "", source_url=URL, use_local_llm=False
    )
    ext.extraction_metadata.confidence_score = 0.95
    ok_pub, errs_pub, pub_doc = publish_in_memory(src, ext)
    assert ok_pub, (name, errs_pub)
    live_rules = StructuredSchemeRules.model_validate(pub_doc["structured_rules"])
    ev = ENGINE.evaluate(live_rules, CITIZEN_RJ_EMPLOYED_25)
    assert ev.status == EvaluationStatus.INELIGIBLE, (name, ev.status, ev.failed_conditions)


def test_confirmed_case_5_extra_unsupported_state_rejected():
    src = "Only residents of Madhya Pradesh are eligible."
    bad = crit("st", "state", "state", "MP or RJ", allowed_values=["Madhya Pradesh", "Rajasthan"])
    ok, errs, _ = verify_src(src, bad)
    assert not ok and any("unsupported_addition" in e and "Rajasthan" in e for e in errs), errs

    # Canonical alias MP <-> Madhya Pradesh still passes!
    good = crit("st", "state", "state", "MP", allowed_values=["Madhya Pradesh"])
    assert verify_src("Only residents of MP are eligible.", good)[0]
    assert verify_src(src, crit("st", "state", "state", "MP", allowed_values=["MP"]))[0]


def test_confirmed_case_6_four_wheeler_exclusion_polarity_truth_table():
    src = "Applicants aged at least 18 years are eligible. Persons owning a four-wheeler are not eligible."
    # Reversed rules MUST be rejected
    for bad_veh in (
        crit("veh", "custom", "owns_four_wheeler", "Four-wheeler", excluded_values=["No"]),
        crit("veh", "custom", "owns_four_wheeler", "Four-wheeler", allowed_values=["Yes"]),
        crit("veh", "custom", "owns_four_wheeler", "Four-wheeler", exact_value=True),
        crit("veh", "custom", "owns_four_wheeler", "Four-wheeler owners are not eligible"),
    ):
        ok, errs, _ = verify_src(src, AGE18(), bad_veh)
        assert not ok and any("polarity_mismatch" in e for e in errs), (bad_veh, errs)

    # Faithful rules MUST pass verification AND satisfy the exact truth table
    for good_veh in (
        crit("veh", "custom", "owns_four_wheeler", "Four-wheeler", excluded_values=["Yes"]),
        crit("veh", "custom", "owns_four_wheeler", "Four-wheeler", allowed_values=["No"]),
        crit("veh", "custom", "owns_four_wheeler", "Four-wheeler", exact_value=False),
    ):
        ok, errs, rules = verify_src(src, AGE18(), good_veh)
        assert ok, (good_veh, errs)
        assert ENGINE.evaluate(rules, CitizenProfile(age=25, scheme_answers={"owns_four_wheeler": "Yes"})).status == EvaluationStatus.INELIGIBLE
        assert ENGINE.evaluate(rules, CitizenProfile(age=25, scheme_answers={"owns_four_wheeler": True})).status == EvaluationStatus.INELIGIBLE
        assert ENGINE.evaluate(rules, CitizenProfile(age=25, scheme_answers={"owns_four_wheeler": "No"})).status == EvaluationStatus.ELIGIBLE
        assert ENGINE.evaluate(rules, CitizenProfile(age=25, scheme_answers={"owns_four_wheeler": False})).status == EvaluationStatus.ELIGIBLE
        assert ENGINE.evaluate(rules, CitizenProfile(age=25)).status == EvaluationStatus.NEEDS_MORE_INFORMATION


def test_confirmed_cases_7_and_8_income_subject_mismatch_rejected_and_eval_isolated():
    # Case 7: Family income in source vs personal income field in rule
    ok7, e7, _ = verify_src(
        "Annual family income must not exceed Rs 2,50,000.",
        crit("inc", "income", "personal_annual_income", "Personal income", max_value=250000),
    )
    assert not ok7 and any("subject_mismatch" in e for e in e7), e7

    # Case 8: Personal income in source vs household annual_income field in rule
    ok8, e8, _ = verify_src(
        "Annual personal income must not exceed Rs 2,50,000.",
        crit("inc", "income", "annual_income", "Household income", max_value=250000),
    )
    assert not ok8 and any("subject_mismatch" in e for e in e8), e8

    # Matched subject MUST verify
    assert verify_src(
        "Annual family income must not exceed Rs 2,50,000.",
        crit("inc", "income", "annual_income", "Household income", max_value=250000),
    )[0]
    assert verify_src(
        "Annual personal income must not exceed Rs 2,50,000.",
        crit("inc", "income", "personal_annual_income", "Personal income", max_value=250000),
    )[0]

    # Evaluation NEVER substitutes household annual_income for personal_annual_income!
    personal_rules = StructuredSchemeRules(
        scheme_key="pers",
        approval_status=ApprovalStatus.APPROVED,
        root_group=ConditionGroup(conditions=[crit("inc", "income", "personal_annual_income", "Personal income", max_value=100000)]),
    )
    p_hh_only = CitizenProfile(annual_income=50000)
    assert ENGINE.evaluate(personal_rules, p_hh_only).status == EvaluationStatus.NEEDS_MORE_INFORMATION
    p_with_personal = CitizenProfile(annual_income=500000, scheme_answers={"personal_annual_income": 80000})
    assert ENGINE.evaluate(personal_rules, p_with_personal).status == EvaluationStatus.ELIGIBLE


def test_confirmed_case_9_genuine_or_group_passes_and_evaluates_truth_table():
    src = "Applicants must be at least 18 years of age or have at least 40% disability."
    or_group = ConditionGroup(
        operator=RuleOperator.OR,
        conditions=[AGE18(), crit("pwd", "disability", "disability_percentage", "40% disability", min_value=40)],
    )
    ok, errs, rules = verify_src(src, root=or_group)
    assert ok, errs

    # Exact truth table required by spec
    assert ENGINE.evaluate(rules, CitizenProfile(age=25, disability_percentage=0)).status == EvaluationStatus.ELIGIBLE
    assert ENGINE.evaluate(rules, CitizenProfile(age=16, disability_percentage=50)).status == EvaluationStatus.ELIGIBLE
    assert ENGINE.evaluate(rules, CitizenProfile(age=16, disability_percentage=20)).status == EvaluationStatus.INELIGIBLE
    assert ENGINE.evaluate(rules, CitizenProfile(age=16)).status == EvaluationStatus.NEEDS_MORE_INFORMATION

    # Wrong AND group for OR source MUST be rejected
    bad_and = ConditionGroup(
        operator=RuleOperator.AND,
        conditions=[AGE18(), crit("pwd", "disability", "disability_percentage", "40% disability", min_value=40)],
    )
    ok_and, errs_and, _ = verify_src(src, root=bad_and)
    assert not ok_and and any("logical_grouping" in e for e in errs_and), errs_and


def test_confirmed_case_10_live_audit_reconstructs_live_passages_and_detects_withdrawal():
    old_src = "Fixture Scheme. Applicants must be at least 18 years of age."
    doc = {
        "scheme_key": "fx10", "name": "Fixture Scheme", "state": "Central", "published": True,
        "verification_level": "machine_validated", "verifier_version": auto_publisher.VERIFIER_VERSION,
        "structured_rules": StructuredSchemeRules(
            scheme_key="fx10", approval_status=ApprovalStatus.APPROVED,
            root_group=ConditionGroup(conditions=[AGE18()]),
        ).model_dump(mode="json"),
        "citations": [{"url": URL, "title": "Fixture Scheme", "authority": "mp.gov.in", "reference": "v1",
                       "section": "Eligibility", "quote": old_src, "valid_until": "2099-01-01",
                       "rule_ids": ["age"], "documents": []}],
    }

    # 1. Withdrawn official text (both with and without old threshold)
    r_w1 = audit.audit_record(doc, live=True, fetch=lambda u: {None: "Fixture Scheme. Notice: This scheme has been withdrawn and the old eligibility criteria of 18 years are no longer applicable."})
    assert not r_w1["passed"] and r_w1["status"] == "withdrawn"
    assert any("scheme_withdrawn" in e for e in r_w1["errors"])

    r_w2 = audit.audit_record(doc, live=True, fetch=lambda u: {None: "Fixture Scheme. This scheme has been discontinued."})
    assert not r_w2["passed"] and r_w2["status"] == "withdrawn"

    # 2. Condition removed on live page (must NOT pass using old stored citation!)
    r_rem = audit.audit_record(doc, live=True, fetch=lambda u: {None: "Fixture Scheme. General information portal for citizens."})
    assert not r_rem["passed"] and any("live_rule_unsupported" in e for e in r_rem["errors"])

    # 3. New mandatory condition added on live page
    r_add = audit.audit_record(doc, live=True, fetch=lambda u: {None: "Fixture Scheme. Applicants must be at least 18 years of age. Only farmers are eligible."})
    assert not r_add["passed"] and r_add["status"] == "evidence_conflict"
    assert r_add["diff"]["added_conditions"]

    # 4. Threshold changed on live page
    r_chg = audit.audit_record(doc, live=True, fetch=lambda u: {None: "Fixture Scheme. Applicants must be at least 21 years of age."})
    assert not r_chg["passed"] and r_chg["diff"]["changed_thresholds"]

    # 5. Temporary outage -> evidence_unavailable (distinct from withdrawn!)
    def _boom(_u):
        raise TimeoutError("down")
    r_out = audit.audit_record(doc, live=True, fetch=_boom)
    assert not r_out["passed"] and r_out["status"] == "evidence_unavailable"

    # 6. Empty live response -> evidence_unavailable
    r_emp = audit.audit_record(doc, live=True, fetch=lambda u: {None: "   "})
    assert not r_emp["passed"] and r_emp["status"] == "evidence_unavailable"

    # 7. Unrelated live page -> evidence_conflict
    r_unrel = audit.audit_record(doc, live=True, fetch=lambda u: {None: "Completely Different Health Insurance Portal. Minimum age 18 years."})
    assert not r_unrel["passed"] and r_unrel["status"] == "evidence_conflict"

    # 8. Unchanged valid live page -> PASSED
    r_ok = audit.audit_record(doc, live=True, fetch=lambda u: {None: old_src})
    assert r_ok["passed"] and r_ok["status"] == "passed"


# --------------------------------------------------------------------------- #
# 2. Centralized State, Occupation, Income Range & Student Question Checks
# --------------------------------------------------------------------------- #
def test_state_contextual_recognition_avoids_up_to_false_positive():
    assert ist.find_state_mentions_in_text("Annual income up to ₹2 lakh.") == []
    assert ist.find_state_mentions_in_text("Applicants aged up to 40 years are eligible.") == []
    assert ist.find_state_mentions_in_text("Set up a new micro enterprise.") == []
    assert ist.find_state_mentions_in_text("Sitting MP and MLA are excluded.") == []
    mp_hits = ist.find_state_mentions_in_text("Only residents of MP are eligible.", require_residence_context=True)
    assert [m.state for m in mp_hits] == ["Madhya Pradesh"]
    ml_hits = ist.find_state_mentions_in_text("केवल मध्य प्रदेश के निवासी पात्र हैं।", require_residence_context=True)
    assert [m.state for m in ml_hits] == ["Madhya Pradesh"]
    assert ist.canonical_state("Orissa") == "Odisha"
    assert ist.canonical_state("Pondicherry") == "Puducherry"
    assert ist.canonical_state("Delhi (NCT)") == "Delhi"
    assert ist.canonical_state("M.P.") == "Madhya Pradesh"
    assert len(ist.STATES) == 28 and len(ist.UNION_TERRITORIES) == 8


def test_occupation_distinctions_and_extra_category_rejection():
    # Agricultural worker must NOT match land-owning farmer
    assert cat.canonical_occupation("agricultural worker") == "agricultural_worker"
    assert cat.canonical_occupation("farmer") == "farmer"
    assert cat.occupation_matches("Agricultural Worker", ["Farmer"]) is False
    assert cat.occupation_matches("Cultivator", ["Farmer"]) is True
    assert cat.occupation_matches("Enrolled student", ["Student"]) is True
    assert cat.occupation_matches("Job seeker", ["Unemployed"]) is True

    # Source limited to farmers must reject rule allowing Farmer + Employee
    ok, errs, _ = verify_src(
        "Applicants must be at least 18 years of age. Only farmers are eligible.",
        AGE18(),
        crit("occ", "occupation", "occupation", "Farmer or Employee", allowed_values=["Farmer", "Employee"]),
    )
    assert not ok and any("unsupported_addition" in e and "Employee" in e for e in errs), errs

    # Source limited to SC/ST must reject SC/ST/OBC
    ok2, errs2, _ = verify_src(
        "Only SC/ST applicants are eligible.",
        crit("cat", "category", "social_category", "SC/ST/OBC", allowed_values=["SC", "ST", "OBC"]),
    )
    assert not ok2 and any("unsupported_addition" in e and "OBC" in e for e in errs2), errs2

    # Scheme publishing state alone must NOT infer domicile rule
    ext = ee.StructuredRuleExtractor.extract_from_scheme(
        "no_dom", "Youth Grant", "Madhya Pradesh", "Applicants must be at least 18 years of age.", "", use_local_llm=False
    )
    assert not any(c.condition_type.value == "state" for c in ext.root_group.conditions)


def test_income_ranges_zero_and_student_question():
    rules = StructuredSchemeRules(
        scheme_key="inc_rng", approval_status=ApprovalStatus.APPROVED,
        root_group=ConditionGroup(conditions=[crit("inc", "income", "annual_income", "Household income <= 250000", max_value=250000)]),
    )
    # Entire range satisfies <= 250000 -> ELIGIBLE
    assert ENGINE.evaluate(rules, CitizenProfile(annual_income="₹1,00,000 - ₹2,00,000")).status == EvaluationStatus.ELIGIBLE
    # Entire range violates <= 250000 -> INELIGIBLE
    assert ENGINE.evaluate(rules, CitizenProfile(annual_income="₹3,00,000 - ₹5,00,000")).status == EvaluationStatus.INELIGIBLE
    # Range crosses threshold -> NEEDS_MORE_INFORMATION (never midpoint!)
    assert ENGINE.evaluate(rules, CitizenProfile(annual_income="₹1,00,000 - ₹3,00,000")).status == EvaluationStatus.NEEDS_MORE_INFORMATION
    # Explicit zero income is valid and eligible
    assert ENGINE.evaluate(rules, CitizenProfile(annual_income=0)).status == EvaluationStatus.ELIGIBLE
    assert ENGINE.evaluate(rules, CitizenProfile(annual_income="₹0")).status == EvaluationStatus.ELIGIBLE
    # Student missing income asks for household/family income, NOT personal salary
    student_ev = ENGINE.evaluate(
        StructuredSchemeRules(
            scheme_key="inc_stu", approval_status=ApprovalStatus.APPROVED,
            root_group=ConditionGroup(conditions=[Criterion(rule_id="inc", condition_type="income", field_name="annual_income", description="Income limit", max_value=250000)]),
        ),
        CitizenProfile(occupation="Student"),
    )
    assert student_ev.status == EvaluationStatus.NEEDS_MORE_INFORMATION
    q = student_ev.missing_information[0].question.casefold()
    assert ("household" in q or "family" in q) and "salary" not in q


def test_document_readiness_stays_separate_from_eligibility():
    rules = StructuredSchemeRules(
        scheme_key="doc_sep", approval_status=ApprovalStatus.APPROVED,
        root_group=ConditionGroup(conditions=[AGE18()]),
        required_documents=[ee.DocumentRequirement(doc_name="Samagra Family ID", mandatory_at_application=True)],
    )
    ev = ENGINE.evaluate(rules, CitizenProfile(age=25, documents=[]))
    assert ev.status == EvaluationStatus.ELIGIBLE
    assert "Samagra Family ID" in ev.mandatory_documents_missing


# --------------------------------------------------------------------------- #
# 3. Expanded Categorical, Polarity, State, Subject & OR-Group Mutation Fuzz
# --------------------------------------------------------------------------- #
def test_expanded_semantic_mutation_fuzz():
    rng = random.Random(20261221)
    faithful = false_rejects = mutants = false_accepts = 0
    failures = []

    occ_cases = [
        ("Only farmers are eligible.", "Farmer", "Employee"),
        ("Only students are eligible.", "Student", "Farmer"),
        ("Applicants must be unemployed.", "Unemployed", "Employed"),
        ("Only agricultural workers are eligible.", "Agricultural Worker", "Farmer"),
    ]
    state_cases = [
        ("Only residents of MP are eligible.", "Madhya Pradesh", "Rajasthan"),
        ("Only residents of Uttar Pradesh are eligible.", "Uttar Pradesh", "Bihar"),
        ("Permanent residents of Rajasthan are eligible.", "Rajasthan", "Gujarat"),
        ("Only residents of Tamil Nadu are eligible.", "Tamil Nadu", "Kerala"),
    ]
    excl_cases = [
        ("Persons owning a four-wheeler are not eligible.", "owns_four_wheeler"),
        ("Income tax payers are not eligible.", "income_tax_payer"),
        ("Government employees are not eligible.", "govt_employee"),
    ]

    for _ in range(50):
        # A. Occupation + age + single/plural mutations
        src_o, good_o, extra_o = rng.choice(occ_cases)
        src = f"Applicants must be at least 18 years of age. {src_o}"
        faithful += 1
        good_c = [AGE18(), crit("occ", "occupation", "occupation", good_o, allowed_values=[good_o])]
        if not verify_src(src, *good_c)[0]:
            false_rejects += 1; failures.append(("FR_OCC", src))
        for mut in (
            [AGE18()],  # dropped occupation
            [AGE18(), crit("occ", "occupation", "occupation", extra_o, allowed_values=[extra_o])],  # wrong occ
            [AGE18(), crit("occ", "occupation", "occupation", "both", allowed_values=[good_o, extra_o])],  # extra occ
        ):
            mutants += 1
            if verify_src(src, *mut)[0]:
                false_accepts += 1; failures.append(("FA_OCC", src, mut))

        # B. State + extra state mutations
        src_s, good_s, extra_s = rng.choice(state_cases)
        src2 = f"Applicants must be at least 18 years of age. {src_s}"
        faithful += 1
        if not verify_src(src2, AGE18(), crit("st", "state", "state", good_s, allowed_values=[good_s]))[0]:
            false_rejects += 1; failures.append(("FR_STATE", src2))
        for mut in (
            [AGE18()],
            [AGE18(), crit("st", "state", "state", extra_s, allowed_values=[extra_s])],
            [AGE18(), crit("st", "state", "state", "both", allowed_values=[good_s, extra_s])],
        ):
            mutants += 1
            if verify_src(src2, *mut)[0]:
                false_accepts += 1; failures.append(("FA_STATE", src2, mut))

        # C. Exclusion polarity mutations
        src_e, fname = rng.choice(excl_cases)
        src3 = f"Applicants must be at least 18 years of age. {src_e}"
        faithful += 1
        if not verify_src(src3, AGE18(), crit("ex", "custom", fname, "excl", excluded_values=["Yes"]))[0]:
            false_rejects += 1; failures.append(("FR_EXCL", src3))
        for mut in (
            [AGE18()],
            [AGE18(), crit("ex", "custom", fname, "rev1", excluded_values=["No"])],
            [AGE18(), crit("ex", "custom", fname, "rev2", allowed_values=["Yes"])],
            [AGE18(), crit("ex", "custom", fname, "rev3", exact_value=True)],
        ):
            mutants += 1
            if verify_src(src3, *mut)[0]:
                false_accepts += 1; failures.append(("FA_EXCL", src3, mut))

        # D. Income subject mutations
        amt = rng.choice((100000, 250000, 300000))
        if rng.random() < 0.5:
            src4, good_fn, bad_fn = f"Annual family income must not exceed Rs {amt:,}.", "annual_income", "personal_annual_income"
        else:
            src4, good_fn, bad_fn = f"Annual personal income must not exceed Rs {amt:,}.", "personal_annual_income", "annual_income"
        faithful += 1
        if not verify_src(src4, crit("inc", "income", good_fn, "inc", max_value=amt))[0]:
            false_rejects += 1; failures.append(("FR_SUBJ", src4))
        mutants += 1
        if verify_src(src4, crit("inc", "income", bad_fn, "inc", max_value=amt))[0]:
            false_accepts += 1; failures.append(("FA_SUBJ", src4))

        # E. OR-group mutations
        age_v = rng.choice((18, 21, 60))
        pwd_v = rng.choice((40, 50, 60))
        src5 = f"Applicants must be at least {age_v} years of age or have at least {pwd_v}% disability."
        good_or = ConditionGroup(operator="OR", conditions=[
            crit("a", "age", "dob", min_value=age_v),
            crit("p", "disability", "disability_percentage", min_value=pwd_v),
        ])
        faithful += 1
        if not verify_src(src5, root=good_or)[0]:
            false_rejects += 1; failures.append(("FR_OR", src5))
        bad_and = ConditionGroup(operator="AND", conditions=[
            crit("a", "age", "dob", min_value=age_v),
            crit("p", "disability", "disability_percentage", min_value=pwd_v),
        ])
        mutants += 1
        if verify_src(src5, root=bad_and)[0]:
            false_accepts += 1; failures.append(("FA_OR", src5))

    print(f"\nsemantic fuzz: faithful={faithful} false_rejects={false_rejects} mutants={mutants} false_accepts={false_accepts}")
    assert false_accepts == 0, failures[:5]
    assert false_rejects == 0, failures[:5]
