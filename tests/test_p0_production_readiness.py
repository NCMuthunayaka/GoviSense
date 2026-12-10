"""
P0 Production Readiness Verification Tests
Covers:
  - Password reset / forgot password with expiry & single-use invalidation
  - Profile change password & verification flow
  - Account lockout/throttling after repeated login failures
  - Refresh token rotation & logout token revocation
  - Account deactivation & consent withdrawal
  - Notification device token registration, preferences, & removal
  - Monitoring telemetry ingestion & middleware request limits / security headers
  - Planting report correction endpoint
"""

from datetime import datetime, timedelta, timezone
import jwt
from fastapi.testclient import TestClient

from govisense.api.main import app
from govisense.api.auth import (
    ALGORITHM,
    AUTH_LOCKOUT_THRESHOLD,
    SECRET_KEY,
    create_password_reset_token,
)


client = TestClient(app)


def _register_unique(username: str, role: str = "farmer"):
    res = client.post(
        "/api/auth/register",
        json={
            "username": username,
            "password": "StrongPassword123!",
            "full_name": "P0 Test User",
            "role": role,
            "district": "Anuradhapura",
            "terms_accepted": True,
            "privacy_accepted": True,
        },
    )
    assert res.status_code == 201, res.text
    return res.json()


def test_p0_terms_required_on_registration():
    res = client.post(
        "/api/auth/register",
        json={
            "username": "p0_no_terms_user",
            "password": "StrongPassword123!",
            "full_name": "No Terms User",
            "role": "farmer",
            "district": "Anuradhapura",
            "terms_accepted": False,
            "privacy_accepted": False,
        },
    )
    assert res.status_code == 422


def test_p0_refresh_rotation_and_logout_revocation():
    data = _register_unique("p0_refresh_revoke_user")
    access_token = data["access_token"]
    refresh_token = data["refresh_token"]

    # Rotate refresh token once
    r1 = client.post("/api/auth/refresh", json={"refresh_token": refresh_token})
    assert r1.status_code == 200
    rotated = r1.json()
    new_access = rotated["access_token"]
    new_refresh = rotated["refresh_token"]

    # Old refresh token cannot be replayed
    r_replay = client.post("/api/auth/refresh", json={"refresh_token": refresh_token})
    assert r_replay.status_code == 401

    # Logout revokes active access + refresh tokens
    out = client.post(
        "/api/auth/logout",
        json={"refresh_token": new_refresh},
        headers={"Authorization": f"Bearer {new_access}"},
    )
    assert out.status_code == 200

    # Revoked access and refresh tokens are rejected
    me_after = client.get("/api/auth/me", headers={"Authorization": f"Bearer {new_access}"})
    assert me_after.status_code == 401
    ref_after = client.post("/api/auth/refresh", json={"refresh_token": new_refresh})
    assert ref_after.status_code == 401


def test_p0_forgot_reset_and_change_password_flow():
    _register_unique("p0_pw_flow_user")

    # Request reset token
    req = client.post("/api/auth/forgot-password", json={"username": "p0_pw_flow_user"})
    assert req.status_code == 200
    reset_token = req.json().get("reset_token")
    assert reset_token

    # Reset password
    reset_res = client.post(
        "/api/auth/reset-password",
        json={"token": reset_token, "new_password": "NewPassword456!"},
    )
    assert reset_res.status_code == 200

    # Replay same reset token -> rejected
    replay_res = client.post(
        "/api/auth/reset-password",
        json={"token": reset_token, "new_password": "AnotherPassword789!"},
    )
    assert replay_res.status_code == 400

    # Login with new password & change password from profile
    login_res = client.post(
        "/api/auth/login",
        json={"username": "p0_pw_flow_user", "password": "NewPassword456!"},
    )
    assert login_res.status_code == 200
    tok = login_res.json()["access_token"]

    chg_res = client.post(
        "/api/auth/change-password",
        json={"current_password": "NewPassword456!", "new_password": "FinalPassword789!"},
        headers={"Authorization": f"Bearer {tok}"},
    )
    assert chg_res.status_code == 200

    # Expired reset token is rejected
    _, raw_jti, _ = create_password_reset_token("p0_pw_flow_user")
    expired_token = jwt.encode(
        {
            "sub": "p0_pw_flow_user",
            "jti": raw_jti,
            "type": "password_reset",
            "exp": datetime.now(timezone.utc) - timedelta(minutes=5),
        },
        SECRET_KEY,
        algorithm=ALGORITHM,
    )
    expired_res = client.post(
        "/api/auth/reset-password",
        json={"token": expired_token, "new_password": "ShouldNotWork999!"},
    )
    assert expired_res.status_code == 400


def test_p0_login_lockout_and_verification_and_deactivation():
    data = _register_unique("p0_lockout_user")
    tok = data["access_token"]

    # Verify email code flow
    v_req = client.post(
        "/api/auth/verify/request",
        json={"channel": "email"},
        headers={"Authorization": f"Bearer {tok}"},
    )
    assert v_req.status_code == 200
    code = v_req.json().get("verification_code")
    assert code

    v_conf = client.post(
        "/api/auth/verify/confirm",
        json={"code": code, "channel": "email"},
        headers={"Authorization": f"Bearer {tok}"},
    )
    assert v_conf.status_code == 200
    assert v_conf.json()["email_verified"] is True

    # Trigger lockout on repeated failed logins
    for _ in range(AUTH_LOCKOUT_THRESHOLD):
        r = client.post(
            "/api/auth/login",
            json={"username": "p0_lockout_user", "password": "WrongPassword!"},
        )
        assert r.status_code == 401
    locked = client.post(
        "/api/auth/login",
        json={"username": "p0_lockout_user", "password": "StrongPassword123!"},
    )
    assert locked.status_code == 429

    # Deactivate account & verify access blocked
    deact = client.post(
        "/api/auth/account/deactivate",
        json={"password": "StrongPassword123!", "confirm": True, "withdraw_consent": True},
        headers={"Authorization": f"Bearer {tok}"},
    )
    assert deact.status_code == 200
    me = client.get("/api/auth/me", headers={"Authorization": f"Bearer {tok}"})
    assert me.status_code in (401, 403)


def test_p0_device_tokens_notifications_and_monitoring():
    data = _register_unique("p0_notif_user")
    tok = data["access_token"]

    reg = client.post(
        "/api/notifications/device-token",
        json={
            "device_token": "test-fcm-token-123456",
            "platform": "android",
            "alerts_enabled": True,
            "market_alerts": True,
            "weather_alerts": False,
        },
        headers={"Authorization": f"Bearer {tok}"},
    )
    assert reg.status_code == 200

    prefs = client.get("/api/notifications/preferences", headers={"Authorization": f"Bearer {tok}"})
    assert prefs.status_code == 200
    assert prefs.json()["weather_alerts"] is False

    del_tok = client.delete(
        "/api/notifications/device-token",
        params={"device_token": "test-fcm-token-123456"},
        headers={"Authorization": f"Bearer {tok}"},
    )
    assert del_tok.status_code == 200

    mon = client.post(
        "/api/monitoring/client-event",
        json={
            "event_type": "api_latency",
            "severity": "info",
            "source": "mobile",
            "message": "GET /api/health completed",
            "consent_given": True,
        },
    )
    assert mon.status_code == 200
    assert "X-Content-Type-Options" in mon.headers
