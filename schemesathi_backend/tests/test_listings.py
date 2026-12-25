"""Isolated fixtures only. conftest.py points pytest at a disposable local database."""
from datetime import datetime, timedelta, timezone
import json

from fastapi.testclient import TestClient
import pytest

import main
from listing_verifier import verify
from official_sources import Host, extract_html, public_url, sha
from scheme_updater_worker import build_scheme_doc
from verify_catalogue import publish, run, snapshots

URL = "https://department.goa.gov.in/schemes"
TITLE = "Sample Education and Travel Allowance"
client = TestClient(main.app)


def candidate(name=TITLE, state="Goa"):
    data = {"title": name, "url": URL, "categories": ["Travel"], "level": "State",
            "apply_link": "https://apply.goa.gov.in/", "eligibility": "unreviewed_claim",
            "description": "unreviewed_claim", "application_process": "unreviewed_claim"}
    doc = build_scheme_doc(state, data)
    return {"scheme_key": doc.key, "state": state, "data": data, "content_hash": doc.content_hash,
            "name": name, "is_active": True, "approval_status": "pending_review"}


def source(title=TITLE, url=URL):
    extracted = extract_html(f"<h1>{title}</h1><script>hidden content</script>", url)
    return {url: {**extracted, "url": url, "checked_at": datetime.now(timezone.utc).isoformat(),
                  "sha256": sha("\n".join(extracted["pages"]))}}


@pytest.mark.parametrize("url", [
    "https://example.com/", "https://bad.gov.in@example.com/", "http://department.goa.gov.in/",
    "https://bad.gov.in:43/", "https://myscheme.gov.in/", "https://www.myscheme.gov.in/abc",
    "https://office.gov.in/Login", "https://office.gov.in/?token=secret", "https://[broken", None,
])
def test_private_and_disallowed_sources(url):
    assert public_url(url) is None


def test_evidence_bound_to_content_and_time():
    doc = candidate()
    pages = source("Sample Education &amp; Travel Allowance")
    proof = verify([doc], pages)[0][doc["scheme_key"]]
    assert proof["quote"] == "Sample Education & Travel Allowance"
    assert proof["source_sha256"] == pages[URL]["sha256"]
    assert not verify([doc], pages, datetime.now(timezone.utc) + timedelta(days=2))[0]
    pages[URL]["pages"][0] += " edited"
    assert not verify([doc], pages)[0]
    doc["data"]["title"] += " edited"
    assert not verify([doc], source())[0]


def test_wrong_state_short_or_partial_title_never_published():
    assert not verify([candidate()], source(url="https://mahadbt.maharashtra.gov.in/"))[0]
    assert not verify([candidate()], source("Sample Education and Travel"))[0]
    assert not verify([candidate()], source("Sample Education and Travel Allowances"))[0]
    assert not verify([candidate()], source("Discontinued " + TITLE))[0]
    assert not verify([candidate("Travel")], source())[0]
    assert not verify([candidate(), candidate(TITLE.replace("and", "&"))], source())[0]


@pytest.fixture
def pending(monkeypatch):
    collection = main.db.test_directory
    monkeypatch.setattr(main, "schemes_collection", collection)
    collection.insert_one(candidate())
    yield collection, snapshots(collection)
    collection.drop()


def test_public_listing_is_not_an_approved_scheme(pending):
    collection, docs = pending
    key = docs[0]["scheme_key"]
    pages = source()
    matches, _ = verify(docs, pages)
    assert client.get("/schemes/count").json()["count"] == 0
    assert publish(collection, docs, matches, pages) == (1, 0)
    assert publish(collection, snapshots(collection), matches, pages) == (0, 0)
    query = "?state=Goa&category=Travel&q=Education&level=State"
    assert client.get("/schemes/count" + query).json()["count"] == 1
    assert client.get("/schemes/count?level=Central").json()["count"] == 0
    assert client.get("/schemes?skip=1").json()["schemes"] == []
    assert client.get("/schemes/states").json()["states"] == ["Goa"]
    assert client.get("/schemes/categories").json()["categories"] == ["Travel"]
    for path in ("/schemes" + query, "/schemes/latest", f"/schemes/{key}"):
        response = client.get(path)
        assert "unreviewed_claim" not in response.text and "apply.goa" not in response.text
        item = response.json()
        if "schemes" in item:
            item = item["schemes"][0]
        assert item["verification_scope"] == "official_listing"
        assert item["source_url"] == URL and item["name"] == TITLE
    check = client.post("/eligibility/check", json={"scheme_key": key}).json()
    assert check["status"] == "needs_more_information" and not check["criteria"]
    assert client.get(f"/schemes/{key}/rules").status_code == 404
    assert client.post(f"/schemes/{key}/ask", json={"question": "How?"}).status_code == 404
    response = client.post("/eligibility/recommendations", json={"profile": {"state": "Goa"}})
    assert response.status_code == 200 and key not in response.text
    assert publish(collection, snapshots(collection), {}, {URL: {"error": "not_content"}}) == (1, 0)
    assert client.get(f"/schemes/{key}").status_code == 404


@pytest.mark.parametrize("change", [
    {"content_hash": "changed"}, {"approval_status": "rejected"}, {"is_active": False},
    {"revision": 3}, {"name": "edited"}, {"evidence_conflict": True},
])
def test_changed_record_cannot_be_published_or_remain_visible(pending, change):
    collection, docs = pending
    pages = source()
    matches, _ = verify(docs, pages)
    publish(collection, docs, matches, pages)
    snapshot = snapshots(collection)
    collection.update_one({}, {"$set": change})
    assert publish(collection, snapshot, matches, pages) == (0, 1)
    assert client.get("/schemes/count").json()["count"] == 0


def test_expired_listing_is_hidden(pending):
    collection, docs = pending
    pages = source()
    publish(collection, docs, verify(docs, pages)[0], pages)
    collection.update_one({}, {"$set": {"listing.valid_until": datetime.now(timezone.utc) - timedelta(days=1)}})
    assert client.get("/schemes/count").json()["count"] == 0


def test_same_source_duplicates_and_national_copies():
    shorter = candidate()
    longer = candidate(TITLE + " Scheme")
    pages = source(TITLE + " Scheme")
    matches, reasons = verify([shorter, longer], pages)
    assert set(matches) == {longer["scheme_key"]}
    assert reasons[shorter["scheme_key"]] == "duplicate_listing"
    national = candidate(state="Central")
    for doc in (national, shorter):
        doc["data"]["level"] = "Central"
        doc["content_hash"] = build_scheme_doc(doc["state"], doc["data"]).content_hash
    matches, reasons = verify([national, shorter], source())
    assert set(matches) == {national["scheme_key"]}
    assert reasons[shorter["scheme_key"]] == "duplicate_central"


def test_pdf_requires_page_evidence_and_directory_disambiguation():
    pages = source()
    page = pages[URL]
    page.update(entries=[], pdf=True, pages=["General information", TITLE])
    page["sha256"] = sha("\n".join(page["pages"]))
    doc = candidate()
    proof = verify([doc], pages)[0][doc["scheme_key"]]
    assert proof["page"] == 2 and proof["quote"] == TITLE
    page["pages"][1] = "General information"
    assert not verify([doc], pages)[0]


def test_cached_preview_does_not_write_and_publish_checks_the_same_source(pending, tmp_path):
    collection, _ = pending
    path = tmp_path / "evidence"
    path.mkdir()
    (path / (sha(URL) + ".json")).write_text(json.dumps(source()[URL]), encoding="utf8")
    preview = run(collection, tmp_path, cached_only=True)
    assert preview["matched"] == 1 and not collection.find_one().get("listing")
    applied = run(collection, tmp_path, cached_only=True, apply=True)
    assert applied["visible_total"] == 1 and applied["modified"] == 1
    assert len(list(tmp_path.glob("publish-*.json"))) == 1


def test_disallowed_path_and_private_resolver_are_never_fetched(monkeypatch):
    host = Host("department.goa.gov.in")
    with monkeypatch.context() as local:
        def deny_schemes(url, size):
            assert url.endswith("/robots.txt")
            return b"User-agent: *\nDisallow: /schemes", "text/plain"
        local.setattr(host, "get", deny_schemes)
        with pytest.raises(ValueError, match="robots_disallow"):
            host.read(URL)
    monkeypatch.setattr("socket.getaddrinfo", lambda *args, **kwargs: [(0, 0, 0, "", ("127.0.0.1", 443))])
    with pytest.raises(ValueError, match="private_address"):
        host.get(URL)


def test_script_content_and_malformed_links_cannot_supply_a_title():
    html = f'<h1>Department of Education</h1><a href="https://[broken">Details</a><script>{TITLE}</script>'
    page = extract_html(html, URL)
    assert TITLE not in page["pages"][0]
    assert page["entries"][-1] == ["Details", None, "a"]
