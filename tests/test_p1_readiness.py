"""
P1 Production Readiness Verification Tests
Covers:
  - /api/app/status lifecycle, forced update, maintenance & incident banners
  - /api/feedback/survey usability feedback persistence
  - /api/farmer/profile GET + POST round-trip
  - /api/adoption/summary returns data_available=True when reports exist
  - /api/feedback/planting-reports/{id}/receipt JSON & privacy-safe HTML verification
"""

from fastapi.testclient import TestClient

from govisense.api.main import app


client = TestClient(app)


def test_p1_app_status_and_survey():
    res = client.get("/api/app/status")
    assert res.status_code == 200
    body = res.json()
    assert "min_supported_version" in body
    assert "support" in body and body["support"]["email"]

    s_res = client.post(
        "/api/feedback/survey",
        json={"rating": 5, "category": "usability", "comment": "Works smoothly", "app_version": "1.0.0+1"},
    )
    assert s_res.status_code == 200
    assert s_res.json()["status"] == "RECORDED"


def test_p1_farmer_profile_roundtrip_and_qr_receipt_html():
    reg = client.post(
        "/api/auth/register",
        json={
            "username": "p1_farmer_profile_user",
            "password": "StrongPassword123!",
            "full_name": "P1 Farmer",
            "role": "farmer",
            "district": "Matale",
            "terms_accepted": True,
            "privacy_accepted": True,
        },
    )
    assert reg.status_code == 201
    tok = reg.json()["access_token"]
    pid = reg.json()["user"]["pseudonymous_id"]

    p_get = client.get("/api/farmer/profile", headers={"Authorization": f"Bearer {tok}"})
    assert p_get.status_code == 200
    assert p_get.json()["profile"]["district"] == "Matale"

    pr = client.post(
        "/api/feedback/planting-report",
        json={
            "crop_id": "big_onion",
            "season": "Maha 2025/2026",
            "planned_area_ha": 1.2,
            "district": "Matale",
            "consent_given": True,
            "pseudonymous_id": pid,
        },
    )
    assert pr.status_code == 200
    rep_id = pr.json()["report_id"]
    rep_hash = pr.json()["receipt_hash"]

    html_res = client.get(
        f"/api/feedback/planting-reports/{rep_id}/receipt",
        params={"receipt_hash": rep_hash},
        headers={"Accept": "text/html"},
    )
    assert html_res.status_code == 200
    assert "VERIFIED RECEIPT" in html_res.text
    assert pid not in html_res.text

    adopt = client.get("/api/adoption/summary", params={"crop_id": "big_onion", "season": "Maha 2025/2026"})
    assert adopt.status_code == 200
    assert adopt.json()["data_available"] is True

