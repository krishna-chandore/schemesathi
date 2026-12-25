"""Comprehensive backend correctness, privacy, local AI retrieval & API tests."""

from __future__ import annotations

import os
from copy import deepcopy
from datetime import date, datetime, timedelta, timezone
from uuid import uuid4

import pytest
from fastapi.testclient import TestClient

from eligibility import eligibility_engine as ee
import evidence
import form as form_mod
import main
import user_profile_service as ups


class _Result:
    def __init__(self, inserted_id=None, matched_count=0, upserted_id=None):
        self.inserted_id = inserted_id
        self.matched_count = matched_count
        self.upserted_id = upserted_id


class _Cursor:
    def __init__(self, docs):
        self._docs = list(docs)

    def sort(self, key, direction=1):
        if isinstance(key, str):
            self._docs.sort(key=lambda d: str(d.get(key) or ""), reverse=(direction < 0))
        return self

    def limit(self, n):
        self._docs = self._docs[:n]
        return self

    def __iter__(self):
        return iter(self._docs)


class InMemoryCollection:
    """Minimal isolated Mongo-compatible collection for offline FastAPI route tests."""

    def __init__(self):
        self.docs: list[dict] = []

    @staticmethod
    def _matches(doc: dict, filt: dict) -> bool:
        for k, v in (filt or {}).items():
            if k == "$and":
                if not all(InMemoryCollection._matches(doc, sub) for sub in v):
                    return False
                continue
            if k == "$or":
                if not any(InMemoryCollection._matches(doc, sub) for sub in v):
                    return False
                continue
            val = doc
            for part in k.split("."):
                val = val.get(part) if isinstance(val, dict) else None
            if isinstance(v, dict):
                if "$ne" in v and val == v["$ne"]:
                    return False
                if "$gte" in v and (val is None or str(val) < str(v["$gte"])):
                    return False
                continue
            if hasattr(v, "pattern"):
                if not (isinstance(val, str) and v.search(val)):
                    return False
                continue
            if val != v:
                return False
        return True

    def find_one(self, filt=None, projection=None, sort=None):
        matches = [deepcopy(d) for d in self.docs if self._matches(d, filt or {})]
        if not matches:
            return None
        doc = matches[0]
        if projection and projection.get("_id") == 0:
            doc.pop("_id", None)
        return doc

    def find(self, filt=None, projection=None):
        matches = [deepcopy(d) for d in self.docs if self._matches(d, filt or {})]
        return _Cursor(matches)

    def insert_one(self, doc: dict):
        copy = deepcopy(doc)
        copy.setdefault("_id", uuid4().hex)
        self.docs.append(copy)
        return _Result(inserted_id=copy["_id"])

    def update_one(self, filt: dict, ops: dict, upsert: bool = False):
        for i, d in enumerate(self.docs):
            if self._matches(d, filt):
                self._apply_ops(self.docs[i], ops, is_insert=False)
                return _Result(matched_count=1)
        if upsert:
            new_doc = {"_id": uuid4().hex}
            for k, v in filt.items():
                if not k.startswith("$"):
                    new_doc[k] = v
            self._apply_ops(new_doc, ops, is_insert=True)
            self.docs.append(new_doc)
            return _Result(upserted_id=new_doc["_id"])
        return _Result(matched_count=0)

    def find_one_and_update(self, filt: dict, ops: dict, upsert: bool = False, return_document=None):
        res = self.update_one(filt, ops, upsert=upsert)
        if res.matched_count or res.upserted_id:
            return self.find_one(filt)
        return None

    @staticmethod
    def _set_nested(doc: dict, path: str, value):
        parts = path.split(".")
        cur = doc
        for part in parts[:-1]:
            cur = cur.setdefault(part, {})
        cur[parts[-1]] = value

    @staticmethod
    def _unset_nested(doc: dict, path: str):
        parts = path.split(".")
        cur = doc
        for part in parts[:-1]:
            if not isinstance(cur.get(part), dict):
                return
            cur = cur[part]
        cur.pop(parts[-1], None)

    def _apply_ops(self, doc: dict, ops: dict, is_insert: bool):
        set_keys = set(ops.get("$set", {}))
        unset_keys = set(ops.get("$unset", {}))
        for sk in set_keys:
            for uk in unset_keys:
                if sk == uk or sk.startswith(uk + ".") or uk.startswith(sk + "."):
                    raise ValueError(f"MongoDB WriteError conflict at path '{sk}' vs '{uk}'")
        if is_insert:
            for k, v in ops.get("$setOnInsert", {}).items():
                self._set_nested(doc, k, deepcopy(v))
        for k, v in ops.get("$set", {}).items():
            self._set_nested(doc, k, deepcopy(v))
        for k in ops.get("$unset", {}):
            self._unset_nested(doc, k)


def test_income_parsing_rejects_bool_and_malformed_comma_lakh():
    assert ee.CitizenProfile(annual_income=True).get_parsed_income() is None
    assert ee.CitizenProfile(annual_income=False).get_parsed_income() is None
    assert ee.CitizenProfile(annual_income="1,25,000 Lakh").get_parsed_income() is None
    assert ee.CitizenProfile(annual_income="2.5 Lakh").get_parsed_income() == 250000.0
    assert ee.CitizenProfile(annual_income="₹2,50,000").get_parsed_income() == 250000.0
    assert ee.CitizenProfile(annual_income="Up to ₹1,00,000").get_parsed_income() is None
    assert ee.CitizenProfile(annual_income=180000).get_parsed_income() == 180000.0


def test_calculate_age_prefers_valid_dob_and_falls_back_to_age():
    p_both = ee.CitizenProfile(dob="1990-01-01", age=20)
    assert p_both.calculate_age() >= 36
    assert ee.CitizenProfile(age=29).calculate_age() == 29


def test_eligibility_fixes_peri_urban_education_state_exclusion_and_disability():
    eng = ee.EligibilityEngine()

    # 1. peri_urban is no longer dropped as unknown
    c_area = ee.Criterion(
        rule_id="r_area",
        condition_type=ee.ConditionType.CUSTOM,
        field_name="area_type",
        description="Eligible area",
        allowed_values=["rural", "peri_urban"],
    )
    assert eng._evaluate_criterion(c_area, ee.CitizenProfile(area_type="peri_urban"))[0] == ee.EvaluationStatus.ELIGIBLE

    # 2. EDUCATION with empty allowed_values -> unrestricted (ELIGIBLE)
    c_edu = ee.Criterion(
        rule_id="r_edu",
        condition_type=ee.ConditionType.EDUCATION,
        field_name="education_course",
        description="Any education",
        allowed_values=None,
    )
    assert eng._evaluate_criterion(c_edu, ee.CitizenProfile(study_level="College"))[0] == ee.EvaluationStatus.ELIGIBLE

    # 3. STATE excluded_values normalizes ' (nct)' suffix consistently
    c_st = ee.Criterion(
        rule_id="r_st",
        condition_type=ee.ConditionType.STATE,
        field_name="state",
        description="Exclude Delhi",
        excluded_values=["Delhi"],
    )
    assert eng._evaluate_criterion(c_st, ee.CitizenProfile(state="Delhi (NCT)"))[0] == ee.EvaluationStatus.INELIGIBLE

    # 4. DISABILITY max_value comparison + missing field_name == 'disability_percentage'
    c_dis = ee.Criterion(
        rule_id="r_dis",
        condition_type=ee.ConditionType.DISABILITY,
        field_name="pwd_status",
        description="Up to 80% disability",
        min_value=None,
        max_value=80.0,
    )
    assert eng._evaluate_criterion(c_dis, ee.CitizenProfile(pwd_status="Yes", disability_percentage=60.0))[0] == ee.EvaluationStatus.ELIGIBLE
    assert eng._evaluate_criterion(c_dis, ee.CitizenProfile(pwd_status="Yes", disability_percentage=80.0))[0] == ee.EvaluationStatus.ELIGIBLE
    assert eng._evaluate_criterion(c_dis, ee.CitizenProfile(pwd_status="Yes", disability_percentage=90.0))[0] == ee.EvaluationStatus.INELIGIBLE
    missing_res = eng._evaluate_criterion(c_dis, ee.CitizenProfile(pwd_status="Yes", disability_percentage=None))
    assert missing_res[0] == ee.EvaluationStatus.NEEDS_MORE_INFORMATION
    assert missing_res[2].field_name == "disability_percentage"


def test_document_alias_matching_without_false_bank_equivalence():
    assert ee._is_doc_present("Aadhaar Card", ["Aadhaar Card (UIDAI)"]) is True
    assert ee._is_doc_present("Income Certificate", ["Annual Income Certificate"]) is True
    assert ee._is_doc_present(
        "Aadhaar-linked Bank Account",
        ["Savings bank account or Jan Dhan account details with IFSC"],
    ) is False


def test_multilingual_local_retrieval_and_grounded_highlight(monkeypatch):
    quotes = [
        {
            "title": "PM-KISAN",
            "section": "Benefits & Farmers",
            "quote": "Eligible farmer households receive Rs 6000 per year assistance for agriculture.",
            "authority": "MoA",
            "reference": "PMK-1",
            "url": "https://pmkisan.gov.in",
            "retrieved_at": "2026-12-18",
        },
        {
            "title": "Pre-Matric Scholarship",
            "section": "Income Ceiling",
            "quote": "Annual family income limit shall not exceed Rs 2,50,000.",
            "authority": "MoSJE",
            "reference": "SCH-1",
            "url": "https://scholarships.gov.in",
            "retrieved_at": "2026-12-18",
        },
    ]

    hi_farm = evidence.answer("किसानों को कितना लाभ मिलता है?", quotes)
    assert hi_farm["answer"] == quotes[0]["quote"]
    assert "farmer" in hi_farm.get("matched_concepts", [])

    mr_inc = evidence.answer("वार्षिक उत्पन्न मर्यादा काय आहे?", quotes)
    assert mr_inc["answer"] == quotes[1]["quote"]

    unrelated = evidence.answer("quantum astrophysics spaceship banana", quotes)
    assert unrelated["mode"] == "unavailable" and unrelated["answer"] is None

    # Mock local FLAN-T5 Seq2Seq span returning lowercase substring -> preserves original quote + exact casing
    class FakeTokenizer:
        def __call__(self, *a, **kw):
            return {"input_ids": [[1, 2]]}

        def decode(self, ids, skip_special_tokens=True):
            return "rs 6000 per year assistance"

    class FakeModel:
        def generate(self, **kw):
            return [[10, 11]]

    monkeypatch.setenv("LOCAL_MODEL_DIR", "fixture_local_dir")
    monkeypatch.setattr(evidence, "load_model", lambda _: (FakeTokenizer(), FakeModel()))
    grounded = evidence.answer("How much aid do farmers get?", quotes)
    assert grounded["mode"] == "local"
    assert grounded["highlight"] == "Rs 6000 per year assistance"
    assert grounded["answer"] == quotes[0]["quote"]


def test_rule_extractor_upper_age_and_disability_pct_remain_unapproved():
    rules = ee.StructuredRuleExtractor.extract_from_scheme(
        scheme_key="divyang_grant",
        name="Divyang Mobility Aid",
        state="All India",
        raw_eligibility="Applicant age up to 40 years with minimum 40% disability.",
        raw_documents="UDID Card, Aadhaar Card.",
    )
    assert rules.approval_status == ee.ApprovalStatus.PENDING_REVIEW
    age_crit = next(c for c in rules.root_group.conditions if c.condition_type == ee.ConditionType.AGE)
    pwd_crit = next(c for c in rules.root_group.conditions if c.condition_type == ee.ConditionType.DISABILITY)
    assert age_crit.max_value == 40.0
    assert pwd_crit.min_value == 40.0


def test_nullable_form_explicit_unset_cors_and_persistent_read_notifications(monkeypatch):
    fake_profiles = InMemoryCollection()
    fake_submissions = InMemoryCollection()
    fake_schemes = InMemoryCollection()

    monkeypatch.setattr(ups, "profiles_collection", fake_profiles)
    monkeypatch.setattr(ups, "legacy_form_collection", fake_submissions)
    monkeypatch.setattr(form_mod, "collection", fake_submissions)
    monkeypatch.setattr(main, "form_collection", fake_submissions)
    monkeypatch.setattr(main, "schemes_collection", fake_schemes)

    # Seed (1) open age-milestone scheme + (2) deadline-window scheme
    quote = "Applicants age minimum 18 years before application closing date."
    fake_schemes.docs.append({
        "scheme_key": "youth_aid",
        "name": "Youth Skill Aid",
        "state": "All India",
        "published": True,
        "approval_status": "approved",
        "is_active": True,
        "published_at": datetime.now(timezone.utc) - timedelta(days=5),
        "content_hash": "hash1",
        "data": {"title": "Youth Skill Aid", "level": "Central", "categories": ["Education"]},
        "structured_rules": {
            "scheme_key": "youth_aid",
            "rule_version": 1,
            "approval_status": "approved",
            "root_group": {
                "operator": "AND",
                "conditions": [{
                    "rule_id": "r_age",
                    "condition_type": "age",
                    "field_name": "dob",
                    "description": "Minimum 18 years",
                    "min_value": 18,
                    "is_mandatory": True,
                    "is_clear": True,
                }],
            },
            "required_documents": [],
        },
        "citations": [{
            "scheme_key": "youth_aid",
            "rule_version": 1,
            "state": "All India",
            "content_hash": "hash1",
            "page_hash": "ph1",
            "retrieved_at": datetime.now(timezone.utc).isoformat(),
            "url": "https://example.gov.in/youth",
            "title": "Youth Notice",
            "authority": "MoYAS",
            "reference": "Y-1",
            "section": "1",
            "quote": quote,
            "rule_ids": ["r_age"],
            "documents": [],
            "valid_until": (date.today() + timedelta(days=30)).isoformat(),
        }],
    })
    fake_schemes.docs.append({
        "scheme_key": "kerala_grant",
        "name": "Kerala Study Grant",
        "state": "Kerala",
        "published": True,
        "approval_status": "approved",
        "is_active": True,
        "published_at": datetime.now(timezone.utc) - timedelta(days=5),
        "content_hash": "hash2",
        "data": {"title": "Kerala Study Grant", "level": "State", "categories": ["Education"]},
        "structured_rules": {
            "scheme_key": "kerala_grant",
            "rule_version": 1,
            "approval_status": "approved",
            "application_end_date": (date.today() + timedelta(days=20)).isoformat(),
            "root_group": {
                "operator": "AND",
                "conditions": [{
                    "rule_id": "r_state",
                    "condition_type": "state",
                    "field_name": "state",
                    "description": "Kerala residents",
                    "allowed_values": ["Kerala"],
                    "is_mandatory": True,
                    "is_clear": True,
                }],
            },
            "required_documents": [],
        },
        "citations": [{
            "scheme_key": "kerala_grant",
            "rule_version": 1,
            "state": "Kerala",
            "content_hash": "hash2",
            "page_hash": "ph2",
            "retrieved_at": datetime.now(timezone.utc).isoformat(),
            "url": "https://kerala.gov.in/grant",
            "title": "Kerala Notice",
            "authority": "GoK",
            "reference": "K-1",
            "section": "1",
            "quote": quote,
            "rule_ids": ["r_state"],
            "documents": [],
            "valid_until": (date.today() + timedelta(days=30)).isoformat(),
        }],
    })

    client = TestClient(main.app)
    headers = {"X-Guest-Token": uuid4().hex + uuid4().hex}

    # 1. Submit with local_residence_outside omitted -> MUST stay None/absent (not False!)
    r_sub = client.post("/submit", headers=headers, json={
        "full_name": "Asha Nair",
        "state": "Kerala",
        "dob": "2010-06-01",
    })
    assert r_sub.status_code == 200
    prof = client.get("/profile", headers=headers).json()
    assert prof.get("local_residence_outside") is None
    assert "local_residence_outside" not in prof

    # 2. Save disability_percentage, then explicitly clear it via None ($unset)
    assert client.put("/profiles/me", headers=headers, json={"disability_percentage": 45.0}).json()["disability_percentage"] == 45.0
    cleared = client.put("/profiles/me", headers=headers, json={"disability_percentage": None, "reminders_enabled": True}).json()
    assert "disability_percentage" not in cleared

    # 3. Upcoming milestones includes future age milestone (even when dob is present!) + deadline
    ms = client.get("/upcoming-milestones", headers=headers).json()["milestones"]
    assert any(m.get("milestone_date") == "2028-06-01" for m in ms)
    assert any("deadline" in m.get("subtitle", "").lower() for m in ms)

    # 4. Notifications read yesterday stays read today!
    notif_before = client.get("/notifications", headers=headers).json()
    assert notif_before["unread_count"] >= 1
    assert client.put("/profiles/me", headers=headers, json={"notifications_read_at": datetime.now(timezone.utc).isoformat()}).status_code == 200
    # Backdate BOTH updated_at & notifications_read_at by 1 day to simulate "yesterday"
    yesterday_dt = datetime.now(timezone.utc) - timedelta(days=1)
    fake_profiles.docs[0]["notifications_read_at"] = yesterday_dt
    fake_profiles.docs[0]["updated_at"] = yesterday_dt - timedelta(hours=1)
    notif_today = client.get("/notifications", headers=headers).json()
    assert notif_today["unread_count"] == 0

    # 5. Household size < 1 rejected cleanly with 422
    assert client.put("/profiles/me", headers=headers, json={"household_size": 0}).status_code == 422


def test_real_mongodb_nullable_form_clear_all_zero_false_and_duplicate_submit():
    """Executes directly against conftest's isolated real MongoDB test database (zero Atlas mutation)."""
    uid = "mongo_test_" + uuid4().hex
    email = f"{uid}@example.org"

    # Explicit None for BOTH household_size and documents on brand-new insert -> zero $set/$unset conflict
    res1 = form_mod.save_form(form_mod.FormData(
        clerk_user_id=uid,
        email=email,
        full_name="Test Citizen",
        household_size=None,
        documents=None,
        local_residence_outside=False,
        annual_income="0",
    ))
    assert res1["has_changes"] is True
    saved = ups.UserProfileService.get_profile(clerk_user_id=uid)
    assert saved is not None
    assert "household_size" not in saved
    assert saved["local_residence_outside"] is False
    assert saved["annual_income"] == "0"

    # Identical resubmission MUST NOT produce duplicate form_submissions audit logs
    res_dup = form_mod.save_form(form_mod.FormData(
        clerk_user_id=uid,
        email=email,
        full_name="Test Citizen",
        household_size=None,
        documents=None,
        local_residence_outside=False,
        annual_income="0",
    ))
    assert res_dup["has_changes"] is False
    assert res_dup["audit_id"] is None

    # Set household_size=4 & documents=['Aadhaar Card'], then explicitly clear both & verify Clear All = []
    form_mod.save_form(form_mod.FormData(
        clerk_user_id=uid,
        email=email,
        full_name="Test Citizen",
        household_size=4,
        documents=["Aadhaar Card"],
    ))
    form_mod.save_form(form_mod.FormData(
        clerk_user_id=uid,
        email=email,
        full_name="Test Citizen",
        household_size=None,
        documents=[],
    ))
    after_clear = ups.UserProfileService.get_profile(clerk_user_id=uid)
    assert "household_size" not in after_clear
    assert after_clear["documents"] == []

    # Partial update with documents=None on real MongoDB does not conflict
    upd = ups.UserProfileService.update_profile(ups.CitizenProfileUpdatePayload(
        clerk_user_id=uid,
        documents=None,
        annual_income=0,
    ))
    assert "documents" not in upd
    assert upd["annual_income"] == 0


def test_consent_withdrawal_masks_eligibility_checklist_milestones_and_notifications(monkeypatch):
    fake_profiles = InMemoryCollection()
    fake_submissions = InMemoryCollection()
    fake_schemes = InMemoryCollection()

    monkeypatch.setattr(ups, "profiles_collection", fake_profiles)
    monkeypatch.setattr(ups, "legacy_form_collection", fake_submissions)
    monkeypatch.setattr(form_mod, "collection", fake_submissions)
    monkeypatch.setattr(main, "form_collection", fake_submissions)
    monkeypatch.setattr(main, "schemes_collection", fake_schemes)

    quote = "Applicants belong to SC category with minimum 40% disability."
    fake_schemes.docs.append({
        "scheme_key": "sc_divyang_support",
        "name": "SC Divyang Support Scheme",
        "state": "All India",
        "published": True,
        "approval_status": "approved",
        "is_active": True,
        "published_at": datetime.now(timezone.utc) - timedelta(days=2),
        "content_hash": "h_sc",
        "data": {"title": "SC Divyang Support Scheme", "level": "Central", "categories": ["Social welfare"]},
        "structured_rules": {
            "scheme_key": "sc_divyang_support",
            "rule_version": 1,
            "approval_status": "approved",
            "application_end_date": (date.today() + timedelta(days=15)).isoformat(),
            "root_group": {
                "operator": "AND",
                "conditions": [
                    {
                        "rule_id": "r_cat",
                        "condition_type": "category",
                        "field_name": "social_category",
                        "description": "SC category",
                        "allowed_values": ["SC"],
                        "is_mandatory": True,
                        "is_clear": True,
                    },
                    {
                        "rule_id": "r_pwd",
                        "condition_type": "disability",
                        "field_name": "pwd_status",
                        "description": "Minimum 40% disability",
                        "min_value": 40.0,
                        "is_mandatory": True,
                        "is_clear": True,
                    },
                ],
            },
            "required_documents": [{"doc_name": "Caste Certificate", "mandatory_at_application": True}],
        },
        "citations": [{
            "scheme_key": "sc_divyang_support",
            "rule_version": 1,
            "state": "All India",
            "content_hash": "h_sc",
            "page_hash": "ph_sc",
            "retrieved_at": datetime.now(timezone.utc).isoformat(),
            "url": "https://socialjustice.gov.in/scheme",
            "title": "MSJE Notice",
            "authority": "MSJE",
            "reference": "S-1",
            "section": "1",
            "quote": quote,
            "rule_ids": ["r_cat", "r_pwd"],
            "documents": ["Caste Certificate"],
            "valid_until": (date.today() + timedelta(days=30)).isoformat(),
        }],
    })

    client = TestClient(main.app)
    headers = {"X-Guest-Token": uuid4().hex + uuid4().hex}
    assert client.post("/submit", headers=headers, json={
        "full_name": "Ravi",
        "state": "Madhya Pradesh",
        "social_category": "SC",
        "pwd_status": "Yes",
    }).status_code == 200
    assert client.put("/profiles/me", headers=headers, json={
        "disability_percentage": 60.0,
        "reminders_enabled": True,
        "scheme_answers": {"profile:sensitive_consent": True},
    }).status_code == 200

    # With consent=True -> eligible!
    check_on = client.post("/eligibility/check", headers=headers, json={"scheme_key": "sc_divyang_support"}).json()
    assert check_on["status"] == "eligible"

    # Simulate stale DB fields remaining while consent is explicitly withdrawn (interrupted partial sync or PUT)
    fake_profiles.docs[0]["scheme_answers"]["profile:sensitive_consent"] = False
    fake_profiles.docs[0]["social_category"] = "SC"
    fake_profiles.docs[0]["pwd_status"] = "Yes"
    fake_profiles.docs[0]["disability_percentage"] = 60.0
    fake_profiles.docs[0]["draft"] = {"social_category": "SC", "pwd_status": "Yes"}

    prof_after = client.get("/profile", headers=headers).json()
    assert "social_category" not in prof_after
    assert "disability_percentage" not in prof_after
    assert "social_category" not in (prof_after.get("draft") or {})

    eng_prof = ups.UserProfileService.to_engine_profile(fake_profiles.docs[0])
    assert eng_prof.social_category is None
    assert eng_prof.pwd_status is None
    assert eng_prof.disability_percentage is None

    check_off = client.post("/eligibility/check", headers=headers, json={"scheme_key": "sc_divyang_support"}).json()
    assert check_off["status"] == "needs_more_information"
    assert not check_off["passed_conditions"]
    recs_off = client.post("/eligibility/recommendations", headers=headers, json={"state": "All States"}).json()
    assert recs_off["summary"]["eligible_count"] == 0
    assert client.get("/documents/checklist", headers=headers).json()["documents"]


def test_income_payload_rejects_bool_negative_and_malformed_commas():
    from pydantic import ValidationError

    with pytest.raises(ValidationError):
        ups.CitizenProfileUpdatePayload(annual_income=True)
    with pytest.raises(ValidationError):
        ups.CitizenProfileUpdatePayload(annual_income=False)
    with pytest.raises(ValidationError):
        ups.CitizenProfileUpdatePayload(annual_income="1,2,3")
    with pytest.raises(ValidationError):
        ups.CitizenProfileUpdatePayload(annual_income=-500)

    # Zero & formatted Indian currency stay valid
    p_zero = ups.CitizenProfileUpdatePayload(annual_income=0)
    assert p_zero.annual_income == 0
    p_in = ups.CitizenProfileUpdatePayload(annual_income="₹2,50,000")
    assert ee.CitizenProfile(annual_income=p_in.annual_income).get_parsed_income() == 250000.0
    assert ee.CitizenProfile(annual_income="₹1,00,000 - ₹2,50,000").get_parsed_income() is None
    assert ee.CitizenProfile(annual_income="1,2,3").get_parsed_income() is None


def test_strict_exclusive_bounds_education_farmer_and_extractor():
    eng = ee.EligibilityEngine()

    # 1. Strict below 35 vs inclusive up to 35; strict above 18 vs at least 18
    strict_age = ee.StructuredRuleExtractor.extract_from_scheme(
        scheme_key="youth_strict",
        name="Youth Grant",
        state="All India",
        raw_eligibility="Applicants above 18 years and below 35 years.",
        raw_documents="",
    )
    age_rule = next(c for c in strict_age.root_group.conditions if c.condition_type == ee.ConditionType.AGE)
    assert age_rule.min_exclusive is True and age_rule.max_exclusive is True
    assert eng._evaluate_criterion(age_rule, ee.CitizenProfile(age=18))[0] == ee.EvaluationStatus.INELIGIBLE
    assert eng._evaluate_criterion(age_rule, ee.CitizenProfile(age=35))[0] == ee.EvaluationStatus.INELIGIBLE
    assert eng._evaluate_criterion(age_rule, ee.CitizenProfile(age=19))[0] == ee.EvaluationStatus.ELIGIBLE
    assert eng._evaluate_criterion(age_rule, ee.CitizenProfile(age=34))[0] == ee.EvaluationStatus.ELIGIBLE

    # 2. Education checks both education_course and study_level, keeping 'other' ambiguous
    edu_rule = ee.Criterion(
        rule_id="r_edu",
        condition_type=ee.ConditionType.EDUCATION,
        field_name="education_course",
        description="Undergraduate student",
        allowed_values=["Undergraduate"],
    )
    assert eng._evaluate_criterion(edu_rule, ee.CitizenProfile(study_level="Undergraduate", education_course="B.Tech"))[0] == ee.EvaluationStatus.ELIGIBLE
    assert eng._evaluate_criterion(edu_rule, ee.CitizenProfile(study_level="Other"))[0] == ee.EvaluationStatus.NEEDS_MORE_INFORMATION

    # 3. Farmer land ownership is NEVER assumed when absent
    land_rule = ee.Criterion(
        rule_id="r_land",
        condition_type=ee.ConditionType.CUSTOM,
        field_name="farmer_land_status",
        description="Landowner farmer",
        allowed_values=["Own Agricultural Land"],
    )
    assert eng._evaluate_criterion(land_rule, ee.CitizenProfile(occupation="Farmer"))[0] == ee.EvaluationStatus.NEEDS_MORE_INFORMATION


def test_local_ai_intent_abstention_scheme_isolation_and_versioned_cache():
    evidence.clear_evidence_cache()
    farmer_quotes = [
        {
            "scheme_key": "pm_kisan",
            "rule_version": 1,
            "title": "PM-KISAN",
            "section": "Benefits & Farmers",
            "quote": "Eligible farmer households receive Rs 6,000 per year assistance for agriculture.",
            "authority": "MoA",
            "reference": "PMK-1",
            "url": "https://pmkisan.gov.in/",
            "retrieved_at": "2026-12-18",
        }
    ]
    # Reproduced bug fix: "What is the deadline for farmers?" MUST abstain instead of returning benefits!
    dl_res = evidence.answer("What is the deadline for farmers?", farmer_quotes, scheme_key="pm_kisan", rule_version=1)
    assert dl_res["mode"] == "unavailable" and dl_res["answer"] is None and dl_res["intent"] == "deadline"

    # Cross-scheme isolation rejects passages belonging to a different scheme_key
    wrong = evidence.answer("How much aid do farmers get?", farmer_quotes, scheme_key="other_scheme", rule_version=1)
    assert wrong["mode"] == "unavailable" and wrong["answer"] is None

    # Rule-version cache updates cleanly when rule_version increments
    v1 = evidence.answer("How much aid do farmers get?", farmer_quotes, scheme_key="pm_kisan", rule_version=1)
    assert v1["answer"] == farmer_quotes[0]["quote"]
    updated_quotes = [{**farmer_quotes[0], "rule_version": 2, "quote": "Eligible farmer households receive Rs 8,000 per year assistance."}]
    v2 = evidence.answer("How much aid do farmers get?", updated_quotes, scheme_key="pm_kisan", rule_version=2)
    assert "8,000" in (v2["answer"] or "")


def test_candidate_rules_batch_and_ai_eval_suite():
    import json
    from pathlib import Path
    import eval_local_ai

    batch_path = Path(__file__).with_name("candidate_rules_batch.json")
    candidates = json.loads(batch_path.read_text(encoding="utf-8"))
    assert len(candidates) >= 10
    eng = ee.EligibilityEngine()

    states_seen = set()
    for entry in candidates:
        assert entry["approval_status"] == "pending_review"
        assert entry["review_status"] == "pending_human_review"
        assert evidence.official(entry["source_url"])
        states_seen.add(entry["state"])

        rules = ee.StructuredSchemeRules.model_validate(entry["structured_rules"])
        assert rules.approval_status == ee.ApprovalStatus.PENDING_REVIEW
        assert rules.rule_version == 1

        passages = [evidence.Passage.model_validate(p) for p in entry["evidence"]]
        evidence.validate_coverage(rules, passages)

        # Temporarily approve in memory ONLY to exercise deterministic boundary cases
        approved_rules = rules.model_copy(update={"approval_status": ee.ApprovalStatus.APPROVED})
        for case in entry["boundary_tests"]:
            res = eng.evaluate(approved_rules, ee.CitizenProfile(**case["profile"]))
            assert res.status.value == case["expected_status"], (
                f"{entry['scheme_key']} boundary failed: {case['note']}"
            )

    assert {"Central", "Madhya Pradesh", "Rajasthan"}.issubset(states_seen)

    report = eval_local_ai.run_evaluation()
    assert report["total_cases"] >= 60
    assert report["improved"]["overall_accuracy"] >= 0.98
    assert report["improved"]["abstention_rate"] >= 0.98
    assert report["improved"]["overall_accuracy"] > report["baseline"]["overall_accuracy"]
    # Specifically verify previously missed queries are fixed cleanly
    fail_ids = {row["id"] for row in report["improved"]["failures"]}
    assert "en_08" not in fail_ids and "ta_08" not in fail_ids


def test_local_llm_rule_extractor_source_grounding_and_deadlines():
    # Spoken numbers, deadlines, education & exclusions extracted accurately without auto-approving
    raw = (
        "Applicants who have attained eighteen years of age with annual family income up to two and a half lakh "
        "and 12th pass qualification are eligible. Applicant must not be an income tax payer. "
        "Closing date: 31 December 2026."
    )
    rules = ee.StructuredRuleExtractor.extract_from_scheme(
        scheme_key="youth_grant",
        name="Youth Skilling Assistance",
        state="Madhya Pradesh",
        raw_eligibility=raw,
        raw_documents="Aadhaar Card, Income Certificate",
        local_llm_qa=lambda prompt, ctx: (
            "18 to 35 years" if "age" in prompt.lower() else
            "9999999" if "income" in prompt.lower() else  # hallucinated income not in text -> MUST be ignored!
            ""
        ),
    )
    assert rules.approval_status == ee.ApprovalStatus.PENDING_REVIEW
    assert rules.application_end_date == "2026-12-31"
    assert rules.extraction_metadata is not None
    assert rules.extraction_metadata.llm_used is True

    # Income limit came cleanly from normalized source text (2.5 lakh), NOT hallucinated 9999999
    inc = next(c for c in rules.root_group.conditions if c.condition_type == ee.ConditionType.INCOME)
    assert inc.max_value == 250000.0
    edu = next(c for c in rules.root_group.conditions if c.condition_type == ee.ConditionType.EDUCATION)
    assert "12th Pass" in (edu.allowed_values or [])
    excl = next(c for c in rules.root_group.conditions if c.field_name == "income_tax_payer")
    assert "Yes" in (excl.excluded_values or [])

    # Test real local FLAN-T5 weights automatically when LOCAL_MODEL_DIR is available on disk
    import os
    from pathlib import Path
    flan_dir = Path.home() / "flan-t5-small"
    if flan_dir.is_dir():
        old_env = os.environ.get("LOCAL_MODEL_DIR")
        try:
            os.environ["LOCAL_MODEL_DIR"] = str(flan_dir)
            llm_rules = ee.StructuredRuleExtractor.extract_from_scheme(
                scheme_key="flan_extract_test",
                name="Girl Higher Education Support",
                state="Rajasthan",
                raw_eligibility="Girl students aged 18 to 25 years with annual family income not exceeding Rs 2,50,000.",
                raw_documents="Aadhaar Card, Marksheet",
            )
            assert llm_rules.approval_status == ee.ApprovalStatus.PENDING_REVIEW
            assert llm_rules.extraction_metadata is not None
            assert llm_rules.extraction_metadata.confidence_score >= 0.8
        finally:
            if old_env is None:
                os.environ.pop("LOCAL_MODEL_DIR", None)
            else:
                os.environ["LOCAL_MODEL_DIR"] = old_env


def test_autonomous_pipeline_expiry_reprocess_and_rich_notifications(monkeypatch):
    from database import db
    import scheme_updater_worker as suw
    import redis_cache

    # Safe Redis optional behavior when disabled
    assert redis_cache.get_schemes("Madhya Pradesh") is None
    assert redis_cache.distributed_rate_limit("test_ip", 5) in (None, True)

    fake_col = db["test_auto_" + uuid4().hex[:8]]
    try:
        # 1. Seed a legacy uncertain scheme (needs_admin_review), an expiring scheme, and a missing-cycle scheme
        fake_col.insert_many([
            {
                "scheme_key": "uncertain_s1",
                "name": "Uncertain Youth Support",
                "state": "Rajasthan",
                "is_active": True,
                "published": False,
                "approval_status": "needs_admin_review",
                "original_eligibility_text": "Open to deserving families meeting guidelines.",
                "original_documents_text": "Aadhaar Card",
                "data": {
                    "title": "Uncertain Youth Support",
                    "description": "Students up to 25 years with family income not exceeding 2 lakh get scholarship assistance.",
                    "documents_required": "Aadhaar Card, Income Certificate",
                },
                "structured_rules": {"extraction_metadata": {"confidence_score": 0.4, "reprocess_attempts": 0}},
            },
            {
                "scheme_key": "missing_old_s2",
                "name": "Discontinued State Subsidy",
                "state": "Rajasthan",
                "is_active": True,
                "published": False,
                "approval_status": "pending_review",
                "missed_scrape_cycles": 2,
                "data": {"title": "Discontinued State Subsidy", "source": "MyScheme API"},
            },
        ])

        sample_scraped = [
            {
                "slug": "rj-fresh-grant",
                "title": "Rajasthan Girl Tuition Grant",
                "eligibility": "Girl students aged 18 to 25 years. Valid until 2020-01-01.",
                "documents_required": "Aadhaar Card, Income Certificate",
                "official_link": "https://sje.rajasthan.gov.in/scheme",
                "source": "MyScheme API",
                "scraped_at": "2026-12-18 10:00:00",
            }
        ]
        cfg = suw.UpdaterConfig(
            mongo_uri=main.os.environ["MONGO_URI"],
            mongo_db=db.name,
            schemes_collection=fake_col.name,
            redis_enabled=False,
            states=("Rajasthan",),
        )
        with suw.SchemeUpdater(config=cfg, scraper_func=lambda s: sample_scraped) as updater:
            out = updater.run_autonomous_pipeline(
                states=["Rajasthan"],
                verify_directories=False,
                recheck_evidence=False,
                reprocess_limit=20,
            )

        assert out["update_summary"].new == 1
        assert out["reprocess"]["processed"] >= 1
        assert out["reprocess"]["improved"] >= 1

        # Verify uncertain scheme was upgraded cleanly via reprocess while remaining pending_review
        reproc_doc = fake_col.find_one({"scheme_key": "uncertain_s1"})
        assert reproc_doc["approval_status"] == "pending_review"
        assert reproc_doc["structured_rules"]["extraction_metadata"]["reprocess_attempts"] == 1

        # Verify expired date automatically closed & deactivated scheme
        exp_doc = fake_col.find_one({"name": "Rajasthan Girl Tuition Grant"})
        assert exp_doc["is_active"] is False and exp_doc["application_status"] == "closed"

        # Verify missing_old_s2 reached MISSED_CYCLES_BEFORE_INACTIVE (3) and marked closed
        missed_doc = fake_col.find_one({"scheme_key": "missing_old_s2"})
        assert missed_doc["is_active"] is False and missed_doc["application_status"] == "closed"

        # Verify second scrape change generates rule_diff_summary & policy_changed_at
        changed_scraped = [{**sample_scraped[0], "eligibility": "Girl students aged 18 to 26 years. Valid until 2028-12-31."}]
        with suw.SchemeUpdater(config=cfg, scraper_func=lambda s: changed_scraped) as updater:
            updater.sync_state("Rajasthan", changed_scraped)
        changed_doc = fake_col.find_one({"scheme_key": exp_doc["scheme_key"]})
        assert "Eligibility criteria updated" in changed_doc.get("rule_diff_summary", "")
        assert changed_doc.get("policy_changed_at") is not None

        import auth_security
        # Verify /admin/schemes/reprocess + alerts policy_change / document_missing / opening schedule
        monkeypatch.setattr(main, "schemes_collection", fake_col)
        monkeypatch.setattr(ups, "profiles_collection", db["test_prof_" + uuid4().hex[:8]])
        monkeypatch.setattr(ups, "legacy_form_collection", db["test_sub_" + uuid4().hex[:8]])

        # Promote one scheme to approved with opening window, missing document & policy_changed_at for alerts()
        now = datetime.now(timezone.utc)
        approved_doc = {
            "scheme_key": "alert_test_scheme",
            "name": "Rajasthan Future Opening Scheme",
            "state": "Rajasthan",
            "published": True,
            "approval_status": "approved",
            "is_active": True,
            "source_url": "https://sje.rajasthan.gov.in/",
            "content_hash": "h1",
            "revision": 2,
            "published_at": now,
            "policy_changed_at": now,
            "rule_diff_summary": "Eligibility criteria updated",
            "application_start_date": "2028-01-15",
            "data": {"title": "Rajasthan Future Opening Scheme", "level": "State"},
            "structured_rules": {
                "scheme_key": "alert_test_scheme",
                "rule_version": 2,
                "approval_status": "approved",
                "application_start_date": "2028-01-15",
                "root_group": {
                    "operator": "AND",
                    "conditions": [{
                        "rule_id": "r1",
                        "condition_type": "state",
                        "field_name": "state",
                        "description": "Rajasthan resident",
                        "allowed_values": ["Rajasthan"],
                        "is_clear": True,
                    }],
                },
                "required_documents": [{
                    "doc_name": "Jan Aadhaar",
                    "mandatory_at_application": True,
                    "description": "Jan Aadhaar",
                }],
            },
            "citations": [{
                "scheme_key": "alert_test_scheme",
                "rule_version": 2,
                "state": "Rajasthan",
                "content_hash": "h1",
                "page_hash": "ph1",
                "retrieved_at": now.isoformat(),
                "title": "Rajasthan SJE",
                "authority": "GoR",
                "reference": "R-1",
                "section": "Rules",
                "url": "https://sje.rajasthan.gov.in/",
                "quote": "Permanent residents of Rajasthan are eligible when Jan Aadhaar is presented.",
                "valid_until": "2028-12-31",
                "rule_ids": ["r1"],
                "documents": ["Jan Aadhaar"],
            }],
        }
        fake_col.insert_one(approved_doc)
        saved_profile = {"clerk_user_id": "u1", "state": "Rajasthan", "reminders_enabled": True, "documents": []}
        events, updates = main.alerts(saved_profile)
        assert any(u["category"] == "policy_change" and "Eligibility criteria updated" in u["message"] for u in updates)
        assert any(u["category"] == "document_missing" and "Jan Aadhaar" in u["message"] for u in updates)
        assert any(e.get("milestone_date") == "2028-01-15" and "opens" in e["subtitle"].lower() for e in events)

        client = TestClient(main.app)
        monkeypatch.setenv("REVIEWER_CLERK_IDS", "reviewer_1")
        monkeypatch.setattr(auth_security, "verify_clerk_jwt", lambda tok: {"sub": "reviewer_1", "email_verified": True})
        r = client.post("/admin/schemes/reprocess?limit=5", headers={"Authorization": "Bearer rev_tok"})
        assert r.status_code == 200
        assert r.json()["status"] == "success"
    finally:
        db.drop_collection(fake_col.name)


def test_or_clauses_exceptions_and_semantic_entailment_guard():
    # OR groups + multiple exclusions + strict income/age checks
    text = (
        "Either SC/ST/OBC or BPL families with Small and marginal farmers or landless agricultural labourers "
        "aged 18 to 55 years are eligible. Serving or retired government employees and institutional landholders are excluded. "
        "Annual family income below Rs 2.5 lakh."
    )
    rules = ee.StructuredRuleExtractor.extract_from_scheme(
        scheme_key="kisan_or_test",
        name="State Agriculture & Welfare Support",
        state="Madhya Pradesh",
        raw_eligibility=text,
        raw_documents="Aadhaar Card, Income Certificate",
        use_local_llm=False,
    )
    assert len(rules.root_group.subgroups) == 2
    assert all(sg.operator == ee.RuleOperator.OR for sg in rules.root_group.subgroups)
    excl_fields = {c.field_name for c in rules.root_group.conditions if c.excluded_values}
    assert {"govt_employee", "institutional_landholder"}.issubset(excl_fields)

    eng = ee.EligibilityEngine()
    approved = rules.model_copy(update={"approval_status": ee.ApprovalStatus.APPROVED})
    # Passes via BPL + landless labourer alternative
    ok_res = eng.evaluate(
        approved,
        ee.CitizenProfile(
            state="Madhya Pradesh",
            age=30,
            occupation="Tenant Farmer",
            annual_income=180000,
            social_category="General",
            scheme_answers={"bpl_card_status": "Yes", "govt_employee": "No", "institutional_landholder": "No"},
        ),
    )
    assert ok_res.status == ee.EvaluationStatus.ELIGIBLE

    # Rejected if govt employee even when everything else matches
    rej_res = eng.evaluate(
        approved,
        ee.CitizenProfile(
            state="Madhya Pradesh",
            age=30,
            occupation="Farmer",
            annual_income=180000,
            social_category="SC",
            scheme_answers={"govt_employee": "Yes", "institutional_landholder": "No"},
        ),
    )
    assert rej_res.status == ee.EvaluationStatus.INELIGIBLE

    # Semantic entailment checks
    inc_crit = next(c for c in rules.root_group.conditions if c.condition_type == ee.ConditionType.INCOME)
    assert evidence.verify_rule_against_passage(inc_crit, "Annual family income below Rs 2.5 lakh.")[0] is True
    assert evidence.verify_rule_against_passage(inc_crit, "Annual family income up to Rs 2.5 lakh.")[0] is False  # lacks strict 'below'
    assert evidence.verify_rule_against_passage(inc_crit, "Annual family income below Rs 5 lakh.")[0] is False  # wrong number
    fem_crit = ee.Criterion(
        rule_id="g1",
        condition_type=ee.ConditionType.GENDER,
        field_name="gender",
        description="Women only",
        allowed_values=["Female"],
    )
    assert evidence.verify_rule_against_passage(fem_crit, "Scheme is open to both men and women.")[0] is False


def test_machine_auto_publish_background_matching_and_dedup_notifications(monkeypatch):
    from database import db
    import scheme_updater_worker as suw
    import auth_security
    from auto_publisher import AutoRulePublisher
    from eligibility.eligibility_matcher import BackgroundEligibilityMatcher, NotificationDispatcher

    col = db["test_autopub_" + uuid4().hex[:8]]
    prof_col = db["test_aprof_" + uuid4().hex[:8]]
    snap_col = db["test_asnap_" + uuid4().hex[:8]]
    notif_col = db["test_anotif_" + uuid4().hex[:8]]

    try:
        today_year = date.today().year
        prof_col.insert_one({
            "clerk_user_id": "citizen_auto_1",
            "full_name": "Meera Patel",
            "dob": f"{today_year - 20}-01-10",
            "state": "Madhya Pradesh",
            "gender": "Female",
            "occupation": "Student",
            "annual_income": 150000,
            "documents": ["Aadhaar Card"],
            "reminders_enabled": True,
            "updated_at": datetime.now(timezone.utc),
        })

        official_url = "https://mp.gov.in/girl-scholar-2026"
        official_page_text = (
            "Residents of Madhya Pradesh who are Female Student applicants aged between 18 and 25 years "
            "with annual family income up to Rs 2,50,000 are eligible. "
            "Required documents include Aadhaar Card and Income Certificate. "
            "Last date to apply is 2028-11-30."
        )

        # Scheme 1: valid direct .gov.in source -> should machine auto-publish!
        # Scheme 2: lacks direct .gov.in source -> must stay unverified pending!
        scraped = [
            {
                "slug": "mp-auto-girl-scholar",
                "title": "MP Girl Scholar Support",
                "eligibility": (
                    "Women students aged between 18 and 25 years with annual income up to Rs 2,50,000. "
                    "Last date 2028-11-30."
                ),
                "documents_required": "Aadhaar Card, Income Certificate",
                "official_link": official_url,
                "source": "MyScheme API",
                "scraped_at": "2026-12-18 12:00:00",
            },
            {
                "slug": "mp-unverified-unofficial",
                "title": "Unofficial Link Scheme",
                "eligibility": "Students aged 18 to 25 years.",
                "documents_required": "Aadhaar Card",
                "official_link": "https://example.com/unofficial",
                "source": "MyScheme API",
                "scraped_at": "2026-12-18 12:00:00",
            },
        ]

        dispatched = []
        dispatcher = NotificationDispatcher(
            webhook_url="https://notify.example.local/hook",
            post_fn=lambda url, payload: dispatched.append(payload),
        )
        cfg = suw.UpdaterConfig(
            mongo_uri=os.environ["MONGO_URI"],
            mongo_db=db.name,
            schemes_collection=col.name,
            redis_enabled=False,
            states=("Madhya Pradesh",),
        )
        monkeypatch.setenv("PROFILES_COLLECTION", prof_col.name)
        monkeypatch.setenv("SNAPSHOTS_COLLECTION", snap_col.name)
        monkeypatch.setenv("NOTIFICATIONS_COLLECTION", notif_col.name)
        monkeypatch.setattr(main, "schemes_collection", col)
        monkeypatch.setattr(main, "snapshots_collection", snap_col)
        monkeypatch.setattr(main, "notifications_collection", notif_col)
        monkeypatch.setattr(main, "worker_runs_collection", db["worker_runs"])
        monkeypatch.setattr(ups, "profiles_collection", prof_col)

        with suw.SchemeUpdater(config=cfg, scraper_func=lambda s: scraped) as updater:
            out = updater.run_autonomous_pipeline(
                states=["Madhya Pradesh"],
                auto_publish=True,
                verify_directories=False,
                recheck_evidence=False,
                recalculate_users=True,
                source_fetcher=lambda url: {None: official_page_text} if url == official_url else {},
                dispatcher=dispatcher,
            )

        assert out["auto_publish"]["auto_published"] == 1
        assert out["matcher"]["users_recalculated"] == 1
        assert out["matcher"]["notifications_created"] >= 2  # newly_eligible + document_missing

        pub_doc = col.find_one({"name": "MP Girl Scholar Support"})
        assert pub_doc["published"] is True and pub_doc["approval_status"] == "approved"
        assert pub_doc["structured_rules"]["approved_by"] == "machine-verifier-v1"

        unpub_doc = col.find_one({"name": "Unofficial Link Scheme"})
        assert unpub_doc["published"] is False

        snap = snap_col.find_one({"clerk_user_id": "citizen_auto_1"})
        assert pub_doc["scheme_key"] in snap["eligible_keys"]
        assert len(dispatched) == out["matcher"]["notifications_created"]

        # Running matcher a second time must create ZERO duplicate notifications!
        matcher = BackgroundEligibilityMatcher(
            schemes_col=col,
            profiles_col=prof_col,
            snapshots_col=snap_col,
            notifications_col=notif_col,
            dispatcher=dispatcher,
        )
        repeat = matcher.recalculate_affected_users(changed_states=["Madhya Pradesh"])
        assert repeat["notifications_created"] == 0

        # Citizen age birthday transition -> newly_eligible automatically triggers on recompute!
        prof_col.update_one({"clerk_user_id": "citizen_auto_1"}, {"$set": {"dob": f"{today_year - 17}-01-01"}})
        underage = matcher.evaluate_profile_snapshot(prof_col.find_one({"clerk_user_id": "citizen_auto_1"}))
        assert pub_doc["scheme_key"] not in underage["snapshot"]["eligible_keys"]

        # Delete prior newly_eligible record cleanly, advance age to 18 -> emits newly_eligible!
        notif_col.delete_many({"clerk_user_id": "citizen_auto_1", "category": "newly_eligible"})
        prof_col.update_one({"clerk_user_id": "citizen_auto_1"}, {"$set": {"dob": f"{today_year - 18}-01-01"}})
        turned_18 = matcher.evaluate_profile_snapshot(prof_col.find_one({"clerk_user_id": "citizen_auto_1"}))
        assert pub_doc["scheme_key"] in turned_18["snapshot"]["eligible_keys"]
        assert notif_col.count_documents({"clerk_user_id": "citizen_auto_1", "category": "newly_eligible"}) == 1

        # Verify /health/worker & /admin/schemes/auto-publish endpoints
        client = TestClient(main.app)
        hw = client.get("/health/worker")
        assert hw.status_code == 200 and hw.json()["status"] in ("ok", "partial")
        assert hw.json()["last_run"]["auto_published"] == 1

        monkeypatch.setenv("REVIEWER_CLERK_IDS", "reviewer_1")
        monkeypatch.setattr(auth_security, "verify_clerk_jwt", lambda tok: {"sub": "reviewer_1", "email_verified": True})
        ap = client.post("/admin/schemes/auto-publish?limit=10", headers={"Authorization": "Bearer rev_tok"})
        assert ap.status_code == 200 and "auto_published" in ap.json()
    finally:
        db.drop_collection(col.name)
        db.drop_collection(prof_col.name)
        db.drop_collection(snap_col.name)
        db.drop_collection(notif_col.name)


def test_ai_extractor_strict_llm_income_year_date_doc_digits_and_partial_flag():
    # 1. LLM strict income ('below'), exact date verification (reject year-only guess), occupation/cat consumption
    raw = (
        "Benefit criteria apply for weavers in 2026: "
        "Below Rs 2,50,000 household income for OBC artisan entrepreneurs."
    )
    rules = ee.StructuredRuleExtractor.extract_from_scheme(
        scheme_key="llm_strict_fixes",
        name="Artisan Grant",
        state="All India",
        raw_eligibility=raw,
        raw_documents="Class 10th Marksheet, Form 16, 10+2 Certificate",
        local_llm_qa=lambda prompt, ctx: (
            "below 250000" if "income" in prompt.lower() else
            "2026-01-01" if "last date" in prompt.lower() else  # ONLY year '2026' is in text -> MUST be rejected!
            "Artisan" if "occupation" in prompt.lower() else
            "OBC" if "category" in prompt.lower() else
            ""
        ),
    )
    inc = next(c for c in rules.root_group.conditions if c.condition_type == ee.ConditionType.INCOME)
    assert inc.max_value == 250000.0 and inc.max_exclusive is True
    assert rules.application_end_date is None  # year-only hallucinated deadline rejected!
    assert any(c.condition_type == ee.ConditionType.OCCUPATION and "Worker" in (c.allowed_values or []) for c in rules.root_group.conditions)
    assert any(c.condition_type == ee.ConditionType.CATEGORY and "OBC" in (c.allowed_values or []) for c in rules.root_group.conditions)

    # 2. Partial clause detection: artisan weaver passbook constraint marks needs_admin_review
    assert rules.approval_status == ee.ApprovalStatus.NEEDS_ADMIN_REVIEW
    assert any(not c.is_clear for c in rules.root_group.conditions)

    # 3. Document parser preserves numeric tokens inside document names!
    doc_names = [d.doc_name for d in rules.required_documents]
    assert "Class 10th Marksheet" in doc_names
    assert "Form 16" in doc_names
    assert "10+2 Certificate" in doc_names

    # 4. Unsupported custom condition & omitted source condition must fail semantic verifier
    custom_c = ee.Criterion(
        rule_id="c1",
        condition_type=ee.ConditionType.CUSTOM,
        field_name="handloom_passbook",
        description="Hold handloom weaver passbook",
        allowed_values=["Yes"],
    )
    assert evidence.verify_rule_against_passage(custom_c, "Applicants living in India can apply online.")[0] is False
    partial_rules = ee.StructuredSchemeRules(
        scheme_key="omit_s",
        root_group=ee.ConditionGroup(
            conditions=[
                ee.Criterion(rule_id="st", condition_type=ee.ConditionType.STATE, field_name="state", description="Goa", allowed_values=["Goa"]),
            ]
        ),
    )
    omitted = evidence.detect_omitted_conditions(partial_rules, "Goa residents with annual income limit up to Rs 2 lakh.")
    assert any("income limit" in o for o in omitted)


def test_fair_autopublish_queue_505_users_task_queue_webhook_retries_and_worker_health(monkeypatch):
    from database import db
    from auto_publisher import AutoRulePublisher
    from eligibility.eligibility_matcher import BackgroundEligibilityMatcher, BackgroundTaskQueue, NotificationDispatcher
    import scheme_updater_worker as suw

    col = db["test_fair_s_" + uuid4().hex[:8]]
    prof_col = db["test_fair_p_" + uuid4().hex[:8]]
    snap_col = db["test_fair_sn_" + uuid4().hex[:8]]
    notif_col = db["test_fair_n_" + uuid4().hex[:8]]
    tasks_col = db["test_fair_t_" + uuid4().hex[:8]]

    try:
        # 1. Insert 3 permanently failing schemes BEFORE 1 valid ready scheme -> valid scheme MUST NOT starve even with limit=1 per cooldown!
        for idx in range(3):
            col.insert_one({
                "scheme_key": f"bad_front_{idx}",
                "name": f"Broken Front {idx}",
                "state": "Goa",
                "is_active": True,
                "published": False,
                "approval_status": "pending_review",
                "source_url": "https://example.com/bad",
                "content_hash": f"hb{idx}",
                "revision": 0,
                "auto_verify_attempts": 1,
                "data": {"title": f"Broken Front {idx}"},
                "structured_rules": ee.StructuredRuleExtractor.extract_from_scheme(
                    f"bad_front_{idx}", f"Broken Front {idx}", "Goa", "Residents aged 18 to 30.", "Aadhaar Card", use_local_llm=False
                ).model_dump(mode="json"),
            })
        good_url = "https://goa.gov.in/valid-youth-2026"
        good_txt = "Permanent residents of Goa aged between 18 and 30 years are eligible. Documents: Aadhaar Card."
        good_rules = ee.StructuredRuleExtractor.extract_from_scheme(
            "good_tail", "Goa Youth Plan", "Goa", "Residents aged 18 to 30 years.", "Aadhaar Card", source_url=good_url, use_local_llm=False
        )
        col.insert_one({
            "scheme_key": "good_tail",
            "name": "Goa Youth Plan",
            "state": "Goa",
            "is_active": True,
            "published": False,
            "approval_status": "pending_review",
            "source_url": good_url,
            "content_hash": "hg",
            "revision": 0,
            "auto_verify_attempts": 0,
            "data": {"title": "Goa Youth Plan", "official_link": good_url},
            "structured_rules": good_rules.model_dump(mode="json"),
        })

        pub = AutoRulePublisher(col, source_fetcher=lambda u: {None: good_txt} if u == good_url else {})
        batch1 = pub.run_batch(limit=1)
        # Fair sort puts attempts=0 candidate first, publishing good_tail despite 3 earlier failing docs!
        assert batch1["auto_published"] == 1 and batch1["published_keys"] == ["good_tail"]

        # Failing bad_front docs now get cooldown next_retry_at so next limit=0 sweep skips cooling-down records!
        pub.run_batch(limit=0)
        cooldown_count = col.count_documents({"auto_verify_next_retry_at": {"$gt": datetime.now(timezone.utc)}})
        assert cooldown_count == 3
        batch3 = pub.run_batch(limit=0)
        assert batch3["checked"] == 0

        # 2. Verify > 500 users pagination (505 citizen profiles, zero 500-user cap!)
        now = datetime.now(timezone.utc)
        prof_col.insert_many([
            {
                "clerk_user_id": f"bulk_user_{i}",
                "state": "Goa",
                "dob": "2000-01-01",
                "documents": ["Aadhaar Card"],
                "reminders_enabled": (i == 0),
                "updated_at": now,
            }
            for i in range(505)
        ])

        calls = {"count": 0}
        def flaky_post(url, payload):
            calls["count"] += 1
            if calls["count"] == 1:
                raise ConnectionError("Temporary webhook outage")

        disp = NotificationDispatcher(webhook_url="https://notify.example.local/hook", post_fn=flaky_post, notifications_col=notif_col)
        matcher = BackgroundEligibilityMatcher(
            schemes_col=col, profiles_col=prof_col, snapshots_col=snap_col, notifications_col=notif_col, dispatcher=disp
        )
        all_out = matcher.recalculate_affected_users(changed_states=["Goa"], batch_size=200)
        assert all_out["users_recalculated"] == 505
        assert snap_col.count_documents({}) == 505

        # First webhook failed -> failed_retrying stored -> clear backoff & retry succeeds!
        notif_col.update_many({}, {"$set": {"next_delivery_retry_at": now - timedelta(seconds=5)}})
        retry_res = disp.retry_pending(notif_col)
        assert retry_res["retried"] >= 1 and retry_res["delivered"] >= 1

        # 3. Verify BackgroundTaskQueue enqueues & processes user recompute durably
        queue = BackgroundTaskQueue(tasks_col)
        queue.enqueue_user_recompute("bulk_user_1")
        t_out = queue.process_pending(matcher)
        assert t_out["processed"] == 1 and t_out["succeeded"] == 1

        # 4. Verify worker telemetry status reflects downstream stage errors cleanly (partial, not fake 'ok'!)
        monkeypatch.setenv("SNAPSHOTS_COLLECTION", snap_col.name)
        monkeypatch.setenv("NOTIFICATIONS_COLLECTION", notif_col.name)
        monkeypatch.setenv("PROFILES_COLLECTION", prof_col.name)
        monkeypatch.setenv("TASKS_COLLECTION", tasks_col.name)
        cfg = suw.UpdaterConfig(
            mongo_uri=os.environ["MONGO_URI"], mongo_db=db.name, schemes_collection=col.name, redis_enabled=False, states=("Goa",)
        )
        with suw.SchemeUpdater(config=cfg, scraper_func=lambda s: [{"slug": "x", "title": "Goa X", "eligibility": "Goa"}]) as up:
            monkeypatch.setattr(up, "reprocess_incomplete_schemes", lambda **kw: (_ for _ in ()).throw(RuntimeError("reprocess boom")))
            pipe = up.run_autonomous_pipeline(states=["Goa"], auto_publish=False, recalculate_users=False)
        assert pipe["telemetry"]["status"] == "partial"
        assert "reprocess:RuntimeError" in pipe["telemetry"]["stage_errors"]
    finally:
        db.drop_collection(col.name)
        db.drop_collection(prof_col.name)
        db.drop_collection(snap_col.name)
        db.drop_collection(notif_col.name)
        db.drop_collection(tasks_col.name)


def test_autopublish_compound_pagination_no_skip_and_exact_education_omitted_checks():
    from database import db
    from auto_publisher import AutoRulePublisher

    # 1. Strict education tier matching: Graduate must NOT match 'school' quote!
    grad_crit = ee.Criterion(
        rule_id="edu_grad",
        condition_type=ee.ConditionType.EDUCATION,
        field_name="education_course",
        description="Must be a graduate",
        allowed_values=["Graduate"],
    )
    assert evidence.verify_rule_against_passage(grad_crit, "Open to school students in state.")[0] is False
    assert evidence.verify_rule_against_passage(grad_crit, "Applicants holding a Graduate / Bachelor degree are eligible.")[0] is True

    # 2. Expanded omitted-condition detection rejects omitted education, widow status, landholding, marks
    base_rules = ee.StructuredSchemeRules(
        scheme_key="omit_ext",
        root_group=ee.ConditionGroup(
            conditions=[
                ee.Criterion(rule_id="st", condition_type=ee.ConditionType.STATE, field_name="state", description="Goa", allowed_values=["Goa"]),
            ]
        ),
    )
    omitted_edu = evidence.detect_omitted_conditions(base_rules, "Residents of Goa who completed 12th pass with minimum 60% marks.")
    assert any("educational qualification" in m for m in omitted_edu)
    assert any("marks/attendance" in m for m in omitted_edu)
    assert any("widow/marital" in m for m in evidence.detect_omitted_conditions(base_rules, "Goa support for widow women."))
    assert any("landholding" in m for m in evidence.detect_omitted_conditions(base_rules, "Farmers owning up to 2 hectares."))

    # 3. Compound (attempts, _id) keyset pagination visits EVERY due document with batch_size=1 even when attempts=1 has a SMALLER _id!
    col = db["test_kp_" + uuid4().hex[:8]]
    try:
        good_url = "https://goa.gov.in/kp-scheme"
        good_txt = "Permanent residents of Goa aged between 18 and 30 years are eligible. Documents: Aadhaar Card."
        rules = ee.StructuredRuleExtractor.extract_from_scheme(
            "kp_s", "KP Scheme", "Goa", "Residents aged 18 to 30 years.", "Aadhaar Card", source_url=good_url, use_local_llm=False
        )
        # Insert attempts=1 FIRST (smaller _id), then attempts=None (legacy), then attempts=0 LAST (larger _id)
        for sk, att in [("kp_att1_small_id", 1), ("kp_att_none_mid_id", None), ("kp_att0_large_id", 0)]:
            r_copy = rules.model_copy(update={"scheme_key": sk})
            doc = {
                "scheme_key": sk,
                "name": f"KP {sk}",
                "state": "Goa",
                "is_active": True,
                "published": False,
                "approval_status": "pending_review",
                "source_url": good_url,
                "content_hash": f"h_{sk}",
                "revision": 0,
                "data": {"title": f"KP {sk}", "official_link": good_url},
                "structured_rules": r_copy.model_dump(mode="json"),
            }
            if att is not None:
                doc["auto_verify_attempts"] = att
            col.insert_one(doc)

        pub = AutoRulePublisher(col, source_fetcher=lambda u: {None: good_txt} if u == good_url else {})
        # Force 1-doc-per-page keyset loop -> MUST visit all 3 docs without skipping smaller _id when attempts increments!
        res = pub.run_batch(limit=0, batch_size=1)
        assert res["checked"] == 3
        assert res["auto_published"] == 3
        assert set(res["published_keys"]) == {"kp_att_none_mid_id", "kp_att0_large_id", "kp_att1_small_id"}
    finally:
        db.drop_collection(col.name)


def test_atomic_task_claim_concurrent_workers_and_stale_profile_overwrite_guard():
    from database import db
    from eligibility.eligibility_matcher import BackgroundEligibilityMatcher, BackgroundTaskQueue

    col = db["test_conc_s_" + uuid4().hex[:8]]
    prof_col = db["test_conc_p_" + uuid4().hex[:8]]
    snap_col = db["test_conc_sn_" + uuid4().hex[:8]]
    notif_col = db["test_conc_n_" + uuid4().hex[:8]]
    tasks_col = db["test_conc_t_" + uuid4().hex[:8]]

    try:
        t_old = datetime.now(timezone.utc) - timedelta(minutes=10)
        t_new = datetime.now(timezone.utc)
        prof_col.insert_one({
            "clerk_user_id": "conc_user",
            "state": "Goa",
            "dob": "1995-01-01",
            "documents": ["Aadhaar Card"],
            "updated_at": t_new,
        })

        matcher = BackgroundEligibilityMatcher(
            schemes_col=col, profiles_col=prof_col, snapshots_col=snap_col, notifications_col=notif_col
        )
        # 1. Newer snapshot MUST NOT be overwritten by older profile_updated_at evaluation!
        matcher.evaluate_profile_snapshot({"clerk_user_id": "conc_user", "state": "Goa", "updated_at": t_new, "full_name": "New Name"})
        matcher.evaluate_profile_snapshot({"clerk_user_id": "conc_user", "state": "Goa", "updated_at": t_old, "full_name": "Stale Name"})
        stored_snap = snap_col.find_one({"clerk_user_id": "conc_user"})
        assert stored_snap["citizen"]["full_name"] == "New Name"

        # 2. Atomic claiming: two concurrent workers race for 1 job -> ONLY ONE gets it!
        q_a = BackgroundTaskQueue(tasks_col, worker_id="worker-A")
        q_b = BackgroundTaskQueue(tasks_col, worker_id="worker-B")
        q_a.enqueue_user_recompute("conc_user")
        claimed_a = q_a.claim_next()
        claimed_b = q_b.claim_next()
        assert claimed_a is not None and claimed_a["claimed_by"] == "worker-A"
        assert claimed_b is None

        # 3. Mid-flight profile update bumps task_revision -> finishing worker-A must NOT mark newer pending task done!
        q_a.enqueue_user_recompute("conc_user")
        # Simulate worker-A trying conditional completion with old revision=1
        old_done = tasks_col.update_one(
            {"_id": claimed_a["_id"], "status": "processing", "task_revision": claimed_a["task_revision"]},
            {"$set": {"status": "done"}},
        )
        assert old_done.matched_count == 0
        latest_job = tasks_col.find_one({"task_key": "recompute_user:conc_user"})
        assert latest_job["status"] == "pending" and latest_job["task_revision"] == 2

        # 4. Expired lease recovery: claim and backdate lease_until -> another worker reclaims!
        claimed_2 = q_a.claim_next(lease_seconds=300)
        assert claimed_2 is not None
        tasks_col.update_one({"_id": claimed_2["_id"]}, {"$set": {"lease_until": datetime.now(timezone.utc) - timedelta(seconds=5)}})
        reclaimed = q_b.claim_next()
        assert reclaimed is not None and reclaimed["claimed_by"] == "worker-B"
    finally:
        db.drop_collection(col.name)
        db.drop_collection(prof_col.name)
        db.drop_collection(snap_col.name)
        db.drop_collection(notif_col.name)
        db.drop_collection(tasks_col.name)


def test_minor_worker_pipeline_and_directory_fixes():
    from auto_publisher import AutoRulePublisher
    from database import db
    from eligibility.eligibility_matcher import BackgroundEligibilityMatcher
    from evidence import detect_omitted_conditions
    from scheme_updater_worker import SchemeUpdater, UpdaterConfig

    # 1. Directory URLs (e.g. myscheme.gov.in) must be skipped by _pick_source_urls, keeping direct .gov.in links.
    col = db["test_fixes_s_" + uuid4().hex[:8]]
    prof_col = db["test_fixes_p_" + uuid4().hex[:8]]
    snap_col = db["test_fixes_sn_" + uuid4().hex[:8]]
    notif_col = db["test_fixes_n_" + uuid4().hex[:8]]
    try:
        pub = AutoRulePublisher(col)
        picked = pub._pick_source_urls({
            "source_url": "https://www.myscheme.gov.in/schemes/abc",
            "data": {"official_link": "https://scholarships.gov.in/scheme-x"},
            "citations": [{"source_url": "https://www.myscheme.gov.in/search"}],
        })
        assert picked == ["https://scholarships.gov.in/scheme-x"]

        # 2. Standalone plural 'widows' / 'divorced' omitted condition must be flagged.
        base_rules = ee.StructuredSchemeRules(
            scheme_key="omit_widow",
            root_group=ee.ConditionGroup(
                conditions=[
                    ee.Criterion(rule_id="st", condition_type=ee.ConditionType.STATE, field_name="state", description="Goa", allowed_values=["Goa"]),
                ]
            ),
        )
        omissions = detect_omitted_conditions(
            base_rules,
            "Pension benefit for widows and divorced women aged 18 to 60 years.",
        )
        assert any("marital" in o for o in omissions), omissions

        # 3. ISO string updated_at in saved citizen profile must parse cleanly for $lte snapshot guard.
        iso_new = datetime.now(timezone.utc).isoformat()
        iso_old = (datetime.now(timezone.utc) - timedelta(minutes=5)).isoformat()
        matcher = BackgroundEligibilityMatcher(
            schemes_col=col, profiles_col=prof_col, snapshots_col=snap_col, notifications_col=notif_col
        )
        matcher.evaluate_profile_snapshot({"clerk_user_id": "iso_u", "state": "Goa", "updated_at": iso_new, "full_name": "Fresh"})
        matcher.evaluate_profile_snapshot({"clerk_user_id": "iso_u", "state": "Goa", "updated_at": iso_old, "full_name": "Stale"})
        assert snap_col.find_one({"clerk_user_id": "iso_u"})["citizen"]["full_name"] == "Fresh"

        # 4. Default worker config aligns with Atlas SchemeSathi / citizen_profiles and fail-fast dead Redis DNS.
        cfg = UpdaterConfig()
        assert cfg.mongo_db == "SchemeSathi"
        bad_cfg = UpdaterConfig(
            mongo_uri=os.environ["MONGO_URI"],
            mongo_db=db.name,
            schemes_collection=col.name,
            redis_enabled=True,
            redis_url="redis://nonexistent.invalid:6379/0",
            states=("Goa",),
        )
        with SchemeUpdater(config=bad_cfg, scraper_func=lambda s: []) as up:
            assert up._redis is None
    finally:
        db.drop_collection(col.name)
        db.drop_collection(prof_col.name)
        db.drop_collection(snap_col.name)
        db.drop_collection(notif_col.name)


def test_task_lease_ownership_and_stale_notification_suppression():
    from database import db
    from eligibility.eligibility_matcher import BackgroundEligibilityMatcher, BackgroundTaskQueue

    col = db["test_own_s_" + uuid4().hex[:8]]
    prof_col = db["test_own_p_" + uuid4().hex[:8]]
    snap_col = db["test_own_sn_" + uuid4().hex[:8]]
    notif_col = db["test_own_n_" + uuid4().hex[:8]]
    tasks_col = db["test_own_t_" + uuid4().hex[:8]]
    try:
        # 1. Lease identity protects BOTH done and fail paths even if same worker_id reclaims after expiry.
        q_a = BackgroundTaskQueue(tasks_col, worker_id="same-worker")
        q_b = BackgroundTaskQueue(tasks_col, worker_id="same-worker")
        q_a.enqueue_user_recompute("lease_u")
        job_a = q_a.claim_next(lease_seconds=10)
        assert job_a and job_a.get("lease_id")
        # Expire A's lease and let B reclaim with a fresh lease_id
        tasks_col.update_one({"_id": job_a["_id"]}, {"$set": {"lease_until": datetime.now(timezone.utc) - timedelta(seconds=5)}})
        job_b = q_b.claim_next(lease_seconds=300)
        assert job_b and job_b["lease_id"] != job_a["lease_id"]

        # Stale worker A attempts done AND fail updates using its old lease_id -> both MUST match 0!
        old_filter = q_a._ownership_filter(job_a["_id"], job_a["task_revision"], job_a["lease_id"])
        assert tasks_col.update_one(old_filter, {"$set": {"status": "done"}}).matched_count == 0
        assert tasks_col.update_one(old_filter, {"$set": {"status": "failed", "attempts": 99}}).matched_count == 0
        cur = tasks_col.find_one({"_id": job_a["_id"]})
        assert cur["status"] == "processing" and cur["lease_id"] == job_b["lease_id"] and int(cur.get("attempts") or 0) == 0

        # 2. Seed one approved scheme eligible for Goa resident aged 25 so notifications WOULD fire if allowed.
        good_url = "https://goa.gov.in/youth-grant"
        quote = "Permanent residents of Goa aged between 18 and 35 years are eligible."
        now = datetime.now(timezone.utc)
        rules = ee.StructuredSchemeRules(
            scheme_key="goa_youth_test",
            rule_version=1,
            approval_status=ee.ApprovalStatus.APPROVED,
            source_url=good_url,
            root_group=ee.ConditionGroup(
                conditions=[
                    ee.Criterion(rule_id="st", condition_type=ee.ConditionType.STATE, field_name="state", description="Goa", allowed_values=["Goa"]),
                    ee.Criterion(rule_id="age", condition_type=ee.ConditionType.AGE, field_name="age", description="18 to 35", min_value=18, max_value=35),
                ]
            ),
        )
        col.insert_one({
            "scheme_key": "goa_youth_test",
            "name": "Goa Youth Grant",
            "state": "Goa",
            "is_active": True,
            "published": True,
            "approval_status": "approved",
            "content_hash": "h1",
            "revision": 1,
            "data": {"title": "Goa Youth Grant", "official_link": good_url},
            "structured_rules": rules.model_dump(mode="json"),
            "citations": [{
                "scheme_key": "goa_youth_test",
                "state": "Goa",
                "rule_version": 1,
                "content_hash": "h1",
                "url": good_url,
                "title": "Goa Youth Grant",
                "authority": "goa.gov.in",
                "reference": "R1",
                "section": "Eligibility",
                "quote": quote,
                "valid_until": "2030-01-01",
                "rule_ids": ["st", "age"],
                "documents": [],
                "page_hash": "ph1",
                "retrieved_at": now.isoformat(),
            }],
        })

        t_old = now - timedelta(minutes=10)
        t_new = now
        prof_col.insert_one({
            "clerk_user_id": "stale_notif_u",
            "state": "Goa",
            "dob": "2000-01-01",
            "reminders_enabled": True,
            "sensitive_consent": True,
            "updated_at": t_new,
        })
        matcher = BackgroundEligibilityMatcher(
            schemes_col=col, profiles_col=prof_col, snapshots_col=snap_col, notifications_col=notif_col
        )
        # First store newer snapshot WITHOUT reminders (so stale alert test checks clean rejection)
        snap_col.insert_one({
            "clerk_user_id": "stale_notif_u",
            "eligible_keys": [],
            "profile_updated_at": t_new,
        })
        # Stale evaluation with t_old MUST be rejected AND emit 0 notifications!
        out_stale = matcher.evaluate_profile_snapshot({
            "clerk_user_id": "stale_notif_u",
            "state": "Goa",
            "dob": "2000-01-01",
            "reminders_enabled": True,
            "sensitive_consent": True,
            "updated_at": t_old,
        })
        assert out_stale["snapshot_accepted"] is False
        assert out_stale["notifications_created"] == 0
        assert notif_col.count_documents({"clerk_user_id": "stale_notif_u"}) == 0

        # Consent withdrawn in live profile mid-flight -> snapshot saved, but 0 notifications emitted!
        prof_col.update_one({"clerk_user_id": "stale_notif_u"}, {"$set": {"sensitive_consent": False}})
        out_consent = matcher.evaluate_profile_snapshot({
            "clerk_user_id": "stale_notif_u",
            "state": "Goa",
            "dob": "2000-01-01",
            "reminders_enabled": True,
            "sensitive_consent": True,
            "updated_at": t_new,
        })
        assert out_consent["snapshot_accepted"] is True
        assert out_consent["notifications_created"] == 0

        # Current, consented, reminders enabled -> notification IS created cleanly and deduped!
        prof_col.update_one({"clerk_user_id": "stale_notif_u"}, {"$set": {"sensitive_consent": True}})
        snap_col.update_one({"clerk_user_id": "stale_notif_u"}, {"$set": {"eligible_keys": []}})
        out_ok = matcher.evaluate_profile_snapshot({
            "clerk_user_id": "stale_notif_u",
            "state": "Goa",
            "dob": "2000-01-01",
            "reminders_enabled": True,
            "sensitive_consent": True,
            "updated_at": t_new,
        })
        assert out_ok["snapshot_accepted"] is True
        assert out_ok["notifications_created"] == 1
        assert notif_col.count_documents({"clerk_user_id": "stale_notif_u", "category": "newly_eligible"}) == 1
    finally:
        db.drop_collection(col.name)
        db.drop_collection(prof_col.name)
        db.drop_collection(snap_col.name)
        db.drop_collection(notif_col.name)
        db.drop_collection(tasks_col.name)


def test_strict_education_tiers_multiple_exclusions_reprocess_guard_and_dir_discovery():
    from auto_publisher import AutoRulePublisher
    from database import db
    import scheme_updater_worker as suw

    engine = ee.EligibilityEngine()
    # 1. Exact Graduate MUST reject Postgraduate and Undergraduate!
    grad_exact = ee.StructuredSchemeRules(
        scheme_key="edu_exact",
        approval_status=ee.ApprovalStatus.APPROVED,
        root_group=ee.ConditionGroup(
            conditions=[
                ee.Criterion(rule_id="e", condition_type=ee.ConditionType.EDUCATION, field_name="education_course", description="Graduate degree holder", allowed_values=["Graduate"]),
            ]
        ),
    )
    assert engine.evaluate(grad_exact, ee.CitizenProfile(education_course="Graduate")).status == ee.EvaluationStatus.ELIGIBLE
    assert engine.evaluate(grad_exact, ee.CitizenProfile(education_course="Postgraduate")).status == ee.EvaluationStatus.INELIGIBLE
    assert engine.evaluate(grad_exact, ee.CitizenProfile(education_course="Undergraduate")).status == ee.EvaluationStatus.INELIGIBLE
    assert engine.evaluate(grad_exact, ee.CitizenProfile(education_course="Pursuing Graduate")).status == ee.EvaluationStatus.INELIGIBLE

    # Minimum Graduate accepts completed Postgraduate, rejects Undergraduate!
    grad_min = ee.StructuredSchemeRules(
        scheme_key="edu_min",
        approval_status=ee.ApprovalStatus.APPROVED,
        root_group=ee.ConditionGroup(
            conditions=[
                ee.Criterion(rule_id="e", condition_type=ee.ConditionType.EDUCATION, field_name="education_course", description="Minimum Graduate qualification", allowed_values=["Graduate"]),
            ]
        ),
    )
    assert engine.evaluate(grad_min, ee.CitizenProfile(education_course="Postgraduate")).status == ee.EvaluationStatus.ELIGIBLE
    assert engine.evaluate(grad_min, ee.CitizenProfile(education_course="Undergraduate")).status == ee.EvaluationStatus.INELIGIBLE

    # evidence.verify_rule_against_passage MUST NOT treat 'postgraduate' or 'undergraduate' as 'Graduate'
    crit_grad = grad_exact.root_group.conditions[0]
    ok_pg, _ = evidence.verify_rule_against_passage(crit_grad, "Only postgraduate degree holders may apply.")
    ok_ug, _ = evidence.verify_rule_against_passage(crit_grad, "Open to undergraduate students.")
    ok_gr, _ = evidence.verify_rule_against_passage(crit_grad, "Applicants must be a graduate degree holder.")
    assert not ok_pg and not ok_ug and ok_gr

    # 2. Multiple exclusions & missing upper age bound caught individually
    partial_rules = ee.StructuredSchemeRules(
        scheme_key="multi_excl",
        root_group=ee.ConditionGroup(
            conditions=[
                ee.Criterion(rule_id="age_only_min", condition_type=ee.ConditionType.AGE, field_name="age", description="Minimum 18", min_value=18),
                ee.Criterion(rule_id="excl_tax", condition_type=ee.ConditionType.CUSTOM, field_name="income_tax_payer", description="Not income tax payer", excluded_values=["yes"]),
            ]
        ),
    )
    omitted = evidence.detect_omitted_conditions(
        partial_rules,
        "Applicants aged between 18 and 60 years in rural areas only. Income tax payers and government employees are excluded. BPL card required.",
    )
    assert any("miss a bound" in m for m in omitted), omitted
    assert any("government_employee" in m for m in omitted), omitted
    assert any("rural/urban" in m for m in omitted), omitted
    assert any("BPL" in m for m in omitted), omitted

    # LLM completeness hook catches uncaptured condition
    omitted_llm = evidence.detect_omitted_conditions(
        partial_rules,
        "Residents aged 18 and above with bank account seeding.",
        qa_fn=lambda _ctx, _q: "Must not hold another active scholarship.",
    )
    assert any("omitted_condition_llm" in m for m in omitted_llm), omitted_llm

    # 3. Reprocessing optimistic concurrency guard: concurrent revision/approval change discards stale result
    col = db["test_reproc_guard_" + uuid4().hex[:8]]
    try:
        doc = {
            "scheme_key": "race_reproc",
            "name": "Race Scheme",
            "state": "Goa",
            "is_active": True,
            "published": False,
            "approval_status": "needs_admin_review",
            "revision": 1,
            "content_hash": "hash_v1",
            "data": {"title": "Race Scheme", "eligibility": "Goa residents aged 18 to 30"},
        }
        ins = col.insert_one(doc)
        cfg = suw.UpdaterConfig(
            mongo_uri=os.environ["MONGO_URI"], mongo_db=db.name, schemes_collection=col.name, redis_enabled=False, states=("Goa",)
        )
        orig_reprocess = ee.StructuredRuleExtractor.reprocess_scheme_doc
        def _mutating_reprocess(*args, **kwargs):
            # Simulate newer approval/revision arriving mid-reprocessing!
            col.update_one({"_id": ins.inserted_id}, {"$set": {"revision": 2, "content_hash": "hash_v2", "approval_status": "approved", "published": True}})
            return orig_reprocess(*args, **kwargs)
        try:
            ee.StructuredRuleExtractor.reprocess_scheme_doc = staticmethod(_mutating_reprocess)
            with suw.SchemeUpdater(config=cfg, scraper_func=lambda s: []) as up:
                stats = up.reprocess_incomplete_schemes(limit=5, fetch_official=False)
        finally:
            ee.StructuredRuleExtractor.reprocess_scheme_doc = orig_reprocess
        assert stats["skipped_stale"] == 1
        fresh = col.find_one({"_id": ins.inserted_id})
        assert fresh["revision"] == 2 and fresh["approval_status"] == "approved" and fresh["published"] is True

        # 4. AutoRulePublisher discovers official link from directory cache & verifies scheme title match
        disc_url = "https://msme.goa.gov.in/schemes/yuva-shakti-grant"
        wrong_url = "https://msme.goa.gov.in/schemes/unrelated-page"
        disc_txt = "Goa Yuva Shakti Grant Scheme. Permanent residents of Goa aged between 18 and 35 years are eligible. Documents: Aadhaar Card."
        disc_rules = ee.StructuredRuleExtractor.extract_from_scheme(
            "goa_yuva_disc", "Goa Yuva Shakti Grant", "Goa", "Residents of Goa aged 18 to 35 years.", "Aadhaar Card", use_local_llm=False
        )
        disc_rules.extraction_metadata.confidence_score = 0.85
        col.insert_one({
            "scheme_key": "goa_yuva_disc",
            "name": "Goa Yuva Shakti Grant",
            "state": "Goa",
            "is_active": True,
            "published": False,
            "approval_status": "pending_review",
            "revision": 0,
            "content_hash": "dh1",
            "source_url": "https://www.myscheme.gov.in/schemes/goa-yuva-shakti-grant",
            "data": {"title": "Goa Yuva Shakti Grant", "level": "State"},
            "structured_rules": disc_rules.model_dump(mode="json"),
        })
        pub = AutoRulePublisher(
            col,
            directory_fetcher=lambda _u: {"entries": [("Unrelated", wrong_url, "a"), ("Goa Yuva Shakti Grant", disc_url, "a")]},
            source_fetcher=lambda u: {None: disc_txt} if u == disc_url else {None: "Different programme text."},
        )
        ok, errs = pub.verify_and_publish_one(col.find_one({"scheme_key": "goa_yuva_disc"}))
        assert ok, errs
        saved_pub = col.find_one({"scheme_key": "goa_yuva_disc"})
        assert saved_pub["published"] is True and saved_pub["source_url"] == disc_url
    finally:
        db.drop_collection(col.name)


def test_gazette_headers_residence_vs_age_monthly_income_and_pdf_scoping():
    from auto_publisher import AutoRulePublisher
    from database import db

    # 1. Residence duration ('more than 15 years') MUST NOT extract as min_age=15
    res_rules = ee.StructuredRuleExtractor.extract_from_scheme(
        "res_test", "Goa Investment Scheme", "Goa",
        "Applicant shall be a resident of Goa for more than 15 years.", "", use_local_llm=False,
    )
    assert not any(c.condition_type == ee.ConditionType.AGE for c in evidence.criteria(res_rules.root_group))

    # 2. Monthly income ('₹8,000 per month') and tiny bare value ('₹4') MUST NOT extract as annual income
    mon_rules = ee.StructuredRuleExtractor.extract_from_scheme(
        "mon_test", "Emp Subsidy", "Goa",
        "Employees earning income below ₹8,000 per month are eligible.", "", use_local_llm=False,
    )
    assert not any(c.condition_type == ee.ConditionType.INCOME for c in evidence.criteria(mon_rules.root_group))
    tiny_rules = ee.StructuredRuleExtractor.extract_from_scheme(
        "tiny_test", "E-Bike", "Goa",
        "Annual income up to ₹4 only.", "", use_local_llm=False,
    )
    assert not any(c.condition_type == ee.ConditionType.INCOME for c in evidence.criteria(tiny_rules.root_group))

    # 3. 'income up to 4.5 lakhs' (plural!) extracts correctly as 450000
    lakh_rules = ee.StructuredRuleExtractor.extract_from_scheme(
        "lakh_test", "Lakh Scheme", "Goa",
        "Annual family income up to 4.5 lakhs.", "", use_local_llm=False,
    )
    inc_cs = [c for c in evidence.criteria(lakh_rules.root_group) if c.condition_type == ee.ConditionType.INCOME]
    assert inc_cs and inc_cs[0].max_value == 450000.0

    # 4. Markdown headings and generic filler lines are excluded from required_documents
    doc_rules = ee.StructuredRuleExtractor.extract_from_scheme(
        "doc_clean", "Doc Clean", "Goa",
        "Resident of Goa aged 18 to 40 years.",
        "##### ***Documents Required At Application Stage***\nAadhaar Card\nAny documents as required by the Nodal Agency to verify details",
        use_local_llm=False,
    )
    assert [d.doc_name for d in doc_rules.required_documents] == ["Aadhaar Card"]

    # 5. Evidence semantic guard rejects Gazette headers, index dates, 'interest' matching 'ST', and 'OFFICIAL GAZETTE — GOVT.'
    st_crit = ee.Criterion(rule_id="s", condition_type=ee.ConditionType.STATE, field_name="state", description="Goa", allowed_values=["Goa"])
    age_crit = ee.Criterion(rule_id="a", condition_type=ee.ConditionType.AGE, field_name="dob", description="Age 6 to 21", min_value=6, max_value=21)
    cat_crit = ee.Criterion(rule_id="c", condition_type=ee.ConditionType.CATEGORY, field_name="social_category", description="ST", allowed_values=["ST"])
    gov_crit = ee.Criterion(rule_id="g", condition_type=ee.ConditionType.CUSTOM, field_name="govt_employee", description="Not govt employee", excluded_values=["yes"])
    inc_crit = ee.Criterion(rule_id="i", condition_type=ee.ConditionType.INCOME, field_name="annual_income", description="Annual income below 8000", max_value=8000)

    assert not evidence.verify_rule_against_passage(st_crit, "By order and in the name of the Governor of Goa.")[0]
    assert not evidence.verify_rule_against_passage(st_crit, "OFFICIAL GAZETTE — GOVT. OF GOA SERIES I No. 21")[0]
    assert not evidence.verify_rule_against_passage(age_crit, "21 23RD AUGUST, 2018 1167 INDEX 6")[0]
    assert not evidence.verify_rule_against_passage(age_crit, "Applicant shall be resident of Goa for more than 15 years.")[0]
    assert not evidence.verify_rule_against_passage(cat_crit, "First interest subsidy scheme for enterprises.")[0]
    assert not evidence.verify_rule_against_passage(gov_crit, "OFFICIAL GAZETTE — GOVT. OF GOA.")[0]
    assert not evidence.verify_rule_against_passage(inc_crit, "Salary below Rs. 8,000/- per month.")[0]

    # 6. Multi-page PDF scoping: rules on page 1 belonging to Scheme A MUST NOT verify Scheme B on page 4!
    col = db["test_pdf_scope_" + uuid4().hex[:8]]
    try:
        sb_rules = ee.StructuredRuleExtractor.extract_from_scheme(
            "scheme_b", "Goa Solar Pump Subsidy", "Goa",
            "Permanent resident of Goa aged between 18 and 45 years.", "", use_local_llm=False,
        )
        sb_rules.extraction_metadata.confidence_score = 0.85
        col.insert_one({
            "scheme_key": "scheme_b",
            "name": "Goa Solar Pump Subsidy",
            "state": "Goa",
            "is_active": True,
            "published": False,
            "approval_status": "pending_review",
            "revision": 0,
            "content_hash": "ps1",
            "source_url": "https://goa.gov.in/compilation.pdf",
            "data": {"title": "Goa Solar Pump Subsidy", "official_link": "https://goa.gov.in/compilation.pdf"},
            "structured_rules": sb_rules.model_dump(mode="json"),
        })
        pages = {
            1: "Other Unrelated Scheme. Permanent resident of Goa aged between 18 and 45 years.",
            2: "Other Scheme details page 2.",
            3: "Another Scheme page 3.",
            4: "Goa Solar Pump Subsidy. Subsidy for solar pumps.",
            5: "Goa Solar Pump Subsidy annexure.",
        }
        pub = AutoRulePublisher(col, source_fetcher=lambda _u: pages)
        ok, errs = pub.verify_and_publish_one(col.find_one({"scheme_key": "scheme_b"}))
        assert not ok, "Must NOT cross-contaminate age rule from page 1 of an unrelated scheme!"
        assert any("not verified" in e for e in errs), errs
    finally:
        db.drop_collection(col.name)
