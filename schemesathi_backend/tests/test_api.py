"""Legacy routes run in-process, isolated by conftest."""
from fastapi.testclient import TestClient
from main import app

requests = TestClient(app, headers={"X-Guest-Token": "a" * 64})
BASE_URL = ""


def test_submit_valid():
    print("2) Submitting a valid form...")
    payload = {
        "name": "Krishna",
        "email": "krishna@example.com",
        "phone": "9876543210",
        "message": "Hello from the test script!",
    }
    r = requests.post(f"{BASE_URL}/submit", json=payload)
    print(f"   Status: {r.status_code}")
    print(f"   Response: {r.json()}\n")
    assert r.status_code == 200


def test_submit_invalid():
    print("3) Submitting an invalid form (bad email, no name) - should be rejected...")
    payload = {"name": "", "email": "not-an-email"}
    r = requests.post(f"{BASE_URL}/submit", json=payload)
    print(f"   Status: {r.status_code} (expected 422)\n")
    assert r.status_code == 422


def test_list():
    print("4) Fetching saved submissions...")
    r = requests.get(f"{BASE_URL}/submissions", params={"limit": 5})
    print(f"   Status: {r.status_code}")
    for doc in r.json():
        print(f"   - {doc.get('name')} | {doc.get('email')} | {doc.get('created_at')}")
    print()
    assert r.status_code == 200
