from datetime import date, timedelta
from uuid import uuid4

import pytest
from fastapi.testclient import TestClient
from pymongo.errors import ServerSelectionTimeoutError

import evidence
import main
from auth_security import ClerkUser, require_reviewer
from eligibility.eligibility_engine import CitizenProfile, ConditionGroup, Criterion, EligibilityEngine, StructuredSchemeRules

client = TestClient(main.app)


def guest():
    return {"X-Guest-Token": uuid4().hex + uuid4().hex}


def rule(key="age", kind="age", **kwargs):
    return Criterion(rule_id=key, field_name=key, description=key, condition_type=kind, **kwargs)


def evaluate(group, **kwargs):
    return EligibilityEngine().evaluate(StructuredSchemeRules(
        scheme_key="sample", approval_status="approved", root_group=group), CitizenProfile(**kwargs))


def test_nested_alternatives_and_unknowns():
    group = ConditionGroup(operator="OR", subgroups=[
        ConditionGroup(conditions=[rule(min_value=20), rule("state", "state", allowed_values=["Goa"])]),
        ConditionGroup(conditions=[rule("exception", "custom", exact_value=True)])])
    assert evaluate(group, age=20, state="Delhi").status == "needs_more_information"
    assert evaluate(group, age=20, state="Delhi", scheme_answers={"exception": False}).status == "ineligible"
    assert evaluate(group, age=19, state="Goa", scheme_answers={"exception": True}).status == "eligible"
    assert evaluate(group, age=20, state="Goa").status == "eligible"
    assert evaluate(group, state="Goa").status == "needs_more_information"


def test_date_and_income_boundaries_and_exclusions():
    group = ConditionGroup(conditions=[
        rule("event", "date", min_date="2026-03-31", max_date="2026-04-01"),
        rule("annual_income", "income", max_value=250000),
        rule("district", "custom", excluded_values=["Excluded"])])
    def check(day, income, district="Sample"):
        return evaluate(group, district=district, annual_income=income, scheme_answers={"event": day}).status
    assert check("2026-03-31", "2.5 lakh") == "eligible"
    assert check("2026-04-01", 250000) == "eligible"
    assert check("2026-04-01", 250001) == "ineligible"
    assert check("2026-04-02", 0) == "ineligible"
    assert check("2026-04-01", "₹1,00,000 - ₹3,00,000") == "needs_more_information"
    assert check("invalid", 0) == "needs_more_information"
    assert check("2026-04-01", 0, "excluded") == "ineligible"


def test_profile_roundtrip_draft_and_isolation():
    a, b = guest(), guest()
    assert client.get("/profiles/me?email=someone@example.org").status_code == 401
    assert client.get("/profile", headers={"Authorization": "Bearer dev_test_token:sample"}).status_code == 401
    assert client.post("/users/sync", json={"clerk_user_id": "other"}, headers=a).status_code == 401
    assert client.get("/admin/schemes/pending-review", headers=a).status_code == 401
    assert client.put("/profiles/me", json={"draft": {"state": "Goa"}}, headers=a).status_code == 200
    draft = client.get("/profile", headers=a).json()
    assert not draft["exists"] and draft["draft"]["state"] == "Goa"
    for h, state in [(a, "Delhi"), (b, "Goa")]:
        r = client.post("/submit", json={"clerk_user_id": "other", "state": state,
                                        "full_name": "Sample", "documents": ["Test"]}, headers=h)
        assert r.status_code == 200 and r.json()["id"]
        assert client.get("/profile", headers=h).json()["draft"] == {}
    assert client.put("/profiles/me", headers=a, json={"state": "Kerala"}).status_code == 200
    assert client.get("/profiles/me?clerk_user_id=other", headers=a).json()["state"] == "Kerala"
    assert client.get("/profiles/me", headers=b).json()["state"] == "Goa"
    assert [x["state"] for x in client.get("/submissions", headers=b).json()] == ["Goa"]
    assert client.put("/profiles/me", headers=b, json={"scheme_answers": {"bad.key": 1}}).status_code == 422


def test_database_errors_are_redacted(monkeypatch):
    def offline(*args, **kwargs):
        raise ServerSelectionTimeoutError("unavailable secret.example")
    monkeypatch.setattr(main.UserProfileService, "get_profile", offline)
    response = client.get("/profile", headers=guest())
    assert response.status_code == 503 and "secret" not in response.text


@pytest.fixture()
def candidate(monkeypatch):
    key = uuid4().hex
    quote = "The minimum age is 21 years. Include a land record."
    doc = {"scheme_key": key, "name": key, "state": "Goa", "content_hash": "sample",
           "approval_status": "pending_review", "data": {"title": key, "categories": ["Fixture"],
           "apply_link": "https://invalid.example/"}}
    main.schemes_collection.insert_one(doc)
    body = {"action": "approve", "structured_rules": {"scheme_key": key,
            "root_group": {"conditions": [rule(min_value=21).model_dump(mode="json")]},
            "required_documents": [{"doc_name": "Land record"}]},
            "evidence": [{"title": "Test", "authority": "Fixture", "reference": "v1",
                          "url": "https://example.gov.in/fixture", "rule_ids": ["age"],
                          "documents": ["Land record"], "quote": quote, "section": "2",
                          "valid_until": (date.today() + timedelta(days=1)).isoformat()}]}
    monkeypatch.setattr(evidence, "text_of", lambda url: {None: quote})
    main.app.dependency_overrides[require_reviewer] = lambda: ClerkUser(clerk_user_id="sample")
    try:
        yield key, body
    finally:
        main.app.dependency_overrides.pop(require_reviewer)
        main.schemes_collection.delete_one({"scheme_key": key})


def test_dynamic_publication_and_evidence(candidate):
    key, body = candidate
    url = f"/admin/schemes/{key}/review"
    assert client.get("/schemes", params={"q": key}).json()["schemes"] == []
    assert client.post("/eligibility/check", json={"allow_unapproved": True, "scheme_key": key}).status_code == 404
    assert client.post(url, json={"action": "approve"}).status_code == 422
    assert client.post(url, json=body).status_code == 200
    assert client.get("/schemes/count", params={"q": key}).json()["count"] == 1
    assert client.get(f"/schemes/{key}").json()["apply_links"] == []
    assert "Fixture" in client.get("/schemes/categories").json()["categories"]
    headers = guest()
    client.post("/submit", headers=headers, json={"state": "Goa", "occupation": "Farmer"})
    check = lambda: client.post("/eligibility/check", headers=headers, json={"scheme_key": key}).json()
    assert check()["status"] == "needs_more_information"
    followup = client.post("/eligibility/check", headers=headers, json={
        "scheme_key": key, "answers": {"age": "1990-04-20", "dob": "1990-04-20"}})
    assert followup.status_code == 200 and followup.json()["status"] == "eligible"
    assert client.get("/notifications", headers=headers).json()["total"] == 0
    client.put("/profiles/me", headers=headers, json={"dob": "1990-01-01", "reminders_enabled": True,
        "saved_schemes": [key], "recorded_status": {key: "Preparing"}, "documents": ["Land record"]})
    assert check()["status"] == "eligible"
    assert check()["criteria"][0]["references"] == [1]
    assert client.get("/documents/checklist", headers=headers).json()["documents"][0]["available"]
    assert client.get("/notifications", headers=headers).json()["total"] >= 1
    assert client.post(url, json=body).json()["revision"] == 2
    for field, value in [("state", "Delhi"), ("rule_version", 1), ("valid_until", "2020-01-01")]:
        main.schemes_collection.update_one({"scheme_key": key}, {"$set": {"citations.0."+field: value}})
        assert check()["status"] == "needs_more_information" and not check()["citations"]
        assert client.post(url, json=body).status_code == 200
    assert client.post(url, json={"action": "withdraw"}).status_code == 200
    assert client.get(f"/schemes/{key}").status_code == 404


def test_reject_conflicts_and_invented_quotes(candidate):
    key, body = candidate
    p = body["evidence"][0]
    url = f"/admin/schemes/{key}/review"
    assert client.post(url, json={**body, "evidence": [p, {**p, "reference": "v2"}]}).status_code == 422
    assert client.post(url, json={**body, "evidence": [{**p, "quote": "Fabricated quotation"}]}).status_code == 422
    assert not evidence.official("https://example.gov.in.invalid.test")
    assert not evidence.official("https://untrusted.test@example.gov.in")


def test_grounding_fallback(monkeypatch):
    monkeypatch.setenv("LOCAL_MODEL_DIR", "fixture")
    monkeypatch.setattr(evidence, "load_model", lambda _: (lambda *a, **kw: {}, None))
    quotes = [{"quote": "The sample document is required."}]
    assert evidence.answer("document", quotes)["answer"] == quotes[0]["quote"]
    assert evidence.answer("unrelated", quotes)["answer"] is None


def test_source_refresh_and_rank_before_limit(candidate, monkeypatch):
    key, body = candidate
    assert client.post(f"/admin/schemes/{key}/review", json=body).status_code == 200
    doc = main.schemes_collection.find_one({"scheme_key": key})
    assert client.get("/schemes/latest", params={"state": "Goa"}).json()["schemes"][0]["evidence_available"]
    assert client.get("/schemes", params={"q": key}).json()["schemes"][0]["evidence_available"]
    h = guest()
    client.post("/submit", headers=h, json={"state": "Goa", "dob": "2010-01-01"})
    client.put("/profiles/me", headers=h, json={"reminders_enabled": True})
    assert client.get("/upcoming-milestones", headers=h).json()["milestones"][0]["milestone_date"] == "2031-01-01"
    def results():
        return client.post("/eligibility/recommendations", headers=h, json={"limit": 1}).json()
    assert results()["ineligible"][0]["scheme_key"] == key
    client.put("/profiles/me", headers=h, json={"dob": "1990-01-01"})
    assert results()["eligible"][0]["scheme_key"] == key
    monkeypatch.setattr(evidence, "text_of", lambda url: {None: "Updated text"})
    evidence.recheck(main.schemes_collection, doc)
    assert results()["needs_more_information"][0]["citations"] == []
    assert client.get(f"/schemes/{key}/rules").status_code == 409
    assert client.post(f"/schemes/{key}/ask", json={"question": "minimum age"}).json()["answer"] is None


def test_worker_retains_key_on_rename_and_resets_publication():
    from scheme_updater_worker import SchemeUpdater, UpdaterConfig
    import os
    config = UpdaterConfig(mongo_uri=os.environ["MONGO_URI"], mongo_db=os.environ["MONGO_DB"],
                           schemes_collection="worker_fixtures", redis_enabled=False)
    with SchemeUpdater(config, scraper_func=lambda state: []) as worker:
        raw = {"slug": "fixture", "title": "Test name", "eligibility": "Sample"}
        worker.sync_state("Goa", [raw])
        old = worker.collection.find_one()
        worker.collection.update_one({"_id": old["_id"]}, {"$set": {"published": True}})
        worker.sync_state("Goa", [{**raw, "title": "Renamed"}])
        assert worker.collection.count_documents({}) == 1
        current = worker.collection.find_one()
        assert current["scheme_key"] == old["scheme_key"] and not current["published"]



def test_document_service_submission_and_ranking(candidate):
    key, body = candidate
    route = "/admin/schemes/candidates"
    payload = {"kind": "document_service", "title": "Fixture farming record", "level": "State",
               "state": "Goa", "categories": ["Agriculture"], "url": "https://example.gov.in/fixture",
               "description": "Example record", "eligibility": "The minimum age is 21 years."}
    assert client.post(route, json={**payload, "published": True}).status_code == 422
    assert client.post(route, json={**payload, "url": "https://invalid.example"}).status_code == 422
    assert client.post(f"/admin/schemes/{key}/review", json=body).status_code == 200
    added = client.post(route, json=payload)
    assert added.status_code == 201
    other = added.json()["scheme_key"]
    try:
        assert client.post(route, json=payload).status_code == 409
        assert client.get(f"/schemes/{other}").status_code == 404
        body["structured_rules"]["scheme_key"] = other
        assert client.post(f"/admin/schemes/{other}/review", json=body).status_code == 200
        assert client.get(f"/schemes/{other}").json()["data"]["kind"] == "document_service"
        latest = client.get("/schemes/latest").json()["schemes"]
        assert {key, other}.issubset({row["scheme_key"] for row in latest})
        result = client.post("/eligibility/recommendations", json={"limit": 1, "profile": {
            "occupation": "Farmer", "state": "Goa", "age": 29}}).json()
        assert result["summary"]["eligible_count"] == 2
        assert [row["scheme_key"] for row in result["eligible"]] == [other]
    finally:
        main.schemes_collection.delete_one({"scheme_key": other})


def test_signed_session_and_reviewer_permissions(monkeypatch):
    import time
    import jwt
    import auth_security as auth
    from cryptography.hazmat.primitives.asymmetric import rsa
    from cryptography.hazmat.primitives.serialization import Encoding, PublicFormat
    key = rsa.generate_private_key(public_exponent=65537, key_size=2048)
    pem = key.public_key().public_bytes(Encoding.PEM, PublicFormat.SubjectPublicKeyInfo)
    monkeypatch.setattr(auth, "_jwk_client", None)
    monkeypatch.setattr(auth, "CLERK_PEM_PUBLIC_KEY", pem.decode())
    monkeypatch.setattr(auth, "CLERK_ISSUER", "https://issuer.example")
    monkeypatch.setattr(auth, "CLERK_AUDIENCE", "fixture")

    def headers(**updates):
        claims = {"iss": auth.CLERK_ISSUER, "aud": "fixture", "sub": "reviewer",
                  "exp": int(time.time()) + 120, **updates}
        return {"Authorization": "Bearer " + jwt.encode(claims, key, algorithm="RS256")}

    url = "/admin/schemes/pending-review"
    assert client.get(url, headers=headers()).status_code == 200
    assert client.get(url, headers=headers(sub="user")).status_code == 403
    assert client.get(url, headers=headers(exp=1)).status_code == 401
    assert client.get(url, headers=headers(iss="https://other.example")).status_code == 401
    assert client.get(url, headers=headers(aud="other")).status_code == 401
    assert client.post("/admin/schemes/candidates", headers=guest(), json={}).status_code == 401


def test_official_publication_requires_matching_snapshot(candidate, tmp_path, monkeypatch):
    import json
    import publish_catalogue
    key, body = candidate
    path = tmp_path / "test.json"
    listing = {"kind": "scheme", "title": "Renamed fixture", "state": "Goa", "level": "State",
               "categories": ["Fixture"], "url": body["evidence"][0]["url"],
               "description": "Testing", "eligibility": "Check minimum age."}
    path.write_text(json.dumps([{"scheme_key": key, "expected_hash": "sample", "expected_revision": 0,
                                 "listing": listing, "decision": body}]))
    stamp = publish_catalogue.run(path, "test")
    assert client.get(f"/schemes/{key}").status_code == 404
    quote = body["evidence"][0]["quote"]
    monkeypatch.setattr(evidence, "text_of", lambda url: {None: quote + " New condition."})
    with pytest.raises(ValueError, match="changed"):
        publish_catalogue.run(path, "test", stamp)
    assert client.get(f"/schemes/{key}").status_code == 404
    monkeypatch.setattr(evidence, "text_of", lambda url: {None: quote})
    publish_catalogue.run(path, "test", stamp)
    assert client.get(f"/schemes/{key}").json()["name"] == listing["title"]
    with pytest.raises(ValueError, match="no longer pending"):
        publish_catalogue.run(path, "test", stamp)
    stored = main.schemes_collection.find_one({"scheme_key": key})
    assert stored["history"][0]["previous"]["name"] == key
    assert stored["import_hash"] == "sample"
    assert stored["content_hash"] == stored["citations"][0]["content_hash"]


def test_recommendation_followups_are_versioned_and_clearable(candidate):
    key, body = candidate
    r = rule("question", "custom").model_dump(mode="json")
    body["structured_rules"]["root_group"]["conditions"] = [r]
    body["evidence"][0]["rule_ids"] = ["question"]
    route = f"/admin/schemes/{key}/review"
    assert client.post(route, json=body).status_code == 200
    h = guest()
    assert client.post("/submit", headers=h, json={"state": "Goa"}).status_code == 200

    def answer(name, value):
        res = client.put("/profiles/me", headers=h, json={"scheme_answers": {name: value}})
        assert res.status_code == 200
        return res.json()["scheme_answers"]

    def group():
        res = client.post("/eligibility/recommendations", json={}, headers=h).json()
        return next(category for category in ("eligible", "needs_more_information", "ineligible")
                    if any(item["scheme_key"] == key for item in res[category]))

    name = f"{key}:1:question"
    answer("other:1:question", "yes")
    assert group() == "needs_more_information"
    answer(name, "yes")
    assert group() == "eligible"
    answer(name, "no")
    assert group() == "ineligible"
    assert name not in answer(name, None)
    assert group() == "needs_more_information"
    answer(name, "yes")
    assert client.post(route, json=body).status_code == 200
    assert group() == "needs_more_information"


def test_nearest_birthday_upper_age(monkeypatch):
    from eligibility import eligibility_engine

    class FixedDate(date):
        @classmethod
        def today(cls):
            return cls(2026, 5, 10)

    monkeypatch.setattr(eligibility_engine, "date", FixedDate)
    group = ConditionGroup(conditions=[rule(min_value=21, max_value=44, nearest_birthday_upper_bound=True)])
    assert evaluate(group, dob="2005-05-11").status == "ineligible"
    assert evaluate(group, dob="1982-04-18").status == "eligible"
    assert evaluate(group, dob="1981-07-24").status == "ineligible"
    assert evaluate(group, age=44).status == "needs_more_information"
    assert evaluate(group, dob="1981-07-24", age=44).status == "ineligible"
