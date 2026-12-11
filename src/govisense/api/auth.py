"""
Authentication and Role-Based Access Control (RBAC) Module for GoviSense
Team DARKBITE · ModelX 2.0 Phase 2
Pilot: Anuradhapura (Big Onion, Chilli)

Provides:
  - Password hashing and verification using passlib[bcrypt]
  - JWT token generation and verification using python-jose (HS256)
  - 30-minute access tokens and 7-day refresh tokens
  - Role enforcement dependencies (farmer and officer) via FastAPI Depends
  - Protected Auth Endpoints:
      POST /api/auth/login   → Returns access + refresh token pair
      POST /api/auth/refresh → Validates refresh token and returns new token pair
      GET  /api/auth/me      → Current authenticated user details
"""

from __future__ import annotations

import os
import hmac
import hashlib
import secrets
import uuid
import logging
import re
from datetime import datetime, timedelta, timezone
from typing import Dict, Any, Optional, List, Union

from fastapi import APIRouter, Body, Depends, HTTPException, status, Request
from fastapi.security import OAuth2PasswordBearer
from jose import JWTError, ExpiredSignatureError, jwt
from pydantic import BaseModel, Field
from sqlalchemy import func, or_
from sqlalchemy.orm import Session

from govisense.db.session import get_db
from govisense.api.email_delivery import (
    EmailDeliveryError,
    is_email_delivery_configured,
    send_officer_registration_code,
    send_password_reset_code,
)
from govisense.db.models import (
    User,
    RevokedTokenModel,
    UserSecurityStateModel,
    FarmerProfileModel,
    ensure_security_tables,
    hash_password as _db_hash_pw,
    verify_password as _db_verify_pw,
)

# ---------------------------------------------------------------------------
# Configuration
# ---------------------------------------------------------------------------

_logger = logging.getLogger("govisense.api.auth")
_DEFAULT_DEV_SECRET = "govisense-production-secret-key-pilot-anuradhapura-2026"
_ENV = os.getenv("GOVISENSE_ENV", "development").strip().lower()
SECRET_KEY = os.getenv("SECRET_KEY", _DEFAULT_DEV_SECRET)
if _ENV == "production" and (SECRET_KEY == _DEFAULT_DEV_SECRET or len(SECRET_KEY) < 32):
    raise RuntimeError(
        "SECRET_KEY must be explicitly set to at least 32 characters when GOVISENSE_ENV=production."
    )
ALGORITHM = "HS256"
ACCESS_TOKEN_EXPIRE_MINUTES = int(os.getenv("ACCESS_TOKEN_EXPIRE_MINUTES", "30"))
REFRESH_TOKEN_EXPIRE_DAYS = int(os.getenv("REFRESH_TOKEN_EXPIRE_DAYS", "7"))
RESET_TOKEN_EXPIRE_MINUTES = int(os.getenv("RESET_TOKEN_EXPIRE_MINUTES", "15"))
PASSWORD_RESET_OTP_EXPIRE_MINUTES = int(os.getenv("PASSWORD_RESET_OTP_EXPIRE_MINUTES", "5"))
PASSWORD_RESET_GRANT_EXPIRE_MINUTES = int(os.getenv("PASSWORD_RESET_GRANT_EXPIRE_MINUTES", "5"))
PASSWORD_RESET_MAX_ATTEMPTS = int(os.getenv("PASSWORD_RESET_MAX_ATTEMPTS", "5"))
AUTH_LOCKOUT_THRESHOLD = int(os.getenv("AUTH_LOCKOUT_THRESHOLD", "5"))
AUTH_LOCKOUT_SECONDS = int(os.getenv("AUTH_LOCKOUT_SECONDS", "900"))
OFFICER_REGISTRATION_CODE_EXPIRE_MINUTES = int(
    os.getenv("OFFICER_REGISTRATION_CODE_EXPIRE_MINUTES", "15")
)

# Password context handled directly via bcrypt (avoids passlib 1.7.4 + bcrypt >=4.0 wrap bug)
pwd_context = None

# OAuth2 scheme - allows optional token in header (auto_error=False to provide custom messages)
oauth2_scheme = OAuth2PasswordBearer(tokenUrl="/api/auth/login", auto_error=False)

router = APIRouter(prefix="/api/auth", tags=["Authentication"])


# ---------------------------------------------------------------------------
# Pydantic Schemas
# ---------------------------------------------------------------------------

class LoginRequest(BaseModel):
    username: str = Field(..., description="Username of the officer or farmer")
    password: str = Field(..., description="Plain-text password")


class RegisterRequest(BaseModel):
    username: str = Field(..., min_length=3, max_length=50, description="Unique username or email")
    password: str = Field(..., min_length=8, max_length=72, description="At least 8 characters")
    full_name: str = Field(..., min_length=2, max_length=128)
    role: str = Field(..., description="farmer or officer")
    district: str = Field(default="Anuradhapura")
    phone_number: Optional[str] = Field(default=None, max_length=32)
    email: Optional[str] = Field(default=None, max_length=254)
    officer_code: Optional[str] = Field(default=None, description="Deprecated; officer registrations require admin approval")
    terms_accepted: bool = Field(default=True)
    privacy_accepted: bool = Field(default=True)


class RefreshRequest(BaseModel):
    refresh_token: str = Field(..., description="Valid refresh token")


class LogoutRequest(BaseModel):
    refresh_token: Optional[str] = None


class ForgotPasswordRequest(BaseModel):
    email: str = Field(..., min_length=3, max_length=254)


class VerifyPasswordResetOTPRequest(BaseModel):
    email: str = Field(..., min_length=3, max_length=254)
    otp: str = Field(..., min_length=6, max_length=6)


class ResetPasswordRequest(BaseModel):
    token: str = Field(..., min_length=1)
    new_password: str = Field(..., min_length=8, max_length=72)
    confirm_password: str = Field(..., min_length=8, max_length=72)


class ChangePasswordRequest(BaseModel):
    current_password: str = Field(..., min_length=1)
    new_password: str = Field(..., min_length=8, max_length=72)


class VerificationRequestPayload(BaseModel):
    username: Optional[str] = None
    channel: str = Field(default="email")


class VerificationConfirmPayload(BaseModel):
    username: Optional[str] = None
    code: str = Field(..., min_length=4, max_length=12)
    channel: str = Field(default="email")


class DeactivateAccountRequest(BaseModel):
    password: Optional[str] = None
    confirm: bool = Field(default=True)
    withdraw_consent: bool = Field(default=True)


class UserProfile(BaseModel):
    id: int
    username: str
    role: str
    email: Optional[str] = None
    full_name: Optional[str] = None
    phone_number: Optional[str] = None
    district: Optional[str] = "Anuradhapura"
    pseudonymous_id: Optional[str] = None
    is_active: bool = True
    created_at: Optional[str] = None
    email_verified: bool = False
    phone_verified: bool = False
    terms_accepted: bool = False
    officer_verified: bool = False
    consent_withdrawn: bool = False


class OfficerRegistrationPending(BaseModel):
    status: str
    message: str
    username: str
    email: str


class OfficerCodeVerificationRequest(BaseModel):
    email: str = Field(..., min_length=3, max_length=254)
    code: str = Field(..., min_length=6, max_length=6)


class PendingOfficerReview(BaseModel):
    username: str
    full_name: Optional[str] = None
    email: str
    district: Optional[str] = None
    approved: bool
    code_expires_at: Optional[datetime] = None


class TokenPair(BaseModel):
    access_token: str
    refresh_token: str
    token_type: str = "bearer"
    expires_in: int = Field(default=1800, description="Access token expiry in seconds (30 mins)")
    user: Optional[UserProfile] = None


# ---------------------------------------------------------------------------
# Password Utilities
# ---------------------------------------------------------------------------

def verify_password(plain_password: str, hashed_password: str) -> bool:
    """
    Verifies a plain password against a hashed password.
    Supports bcrypt ($2b$/$2a$) and gracefully falls back to SHA-256 for initial seed records.
    """
    if not hashed_password:
        return False
    return _db_verify_pw(plain_password, hashed_password)


def get_password_hash(password: str) -> str:
    """Generates a secure bcrypt hash for a given password."""
    return _db_hash_pw(password)


def _validate_new_password(password: str) -> str:
    """Enforce non-blank password and bcrypt 72-byte UTF-8 ceiling."""
    if not password or not password.strip():
        raise HTTPException(
            status_code=status.HTTP_422_UNPROCESSABLE_ENTITY,
            detail="Password cannot be empty or whitespace only.",
        )
    if len(password.encode("utf-8")) > 72:
        raise HTTPException(
            status_code=status.HTTP_422_UNPROCESSABLE_ENTITY,
            detail="Password exceeds the maximum supported length of 72 UTF-8 bytes.",
        )
    return password


# ---------------------------------------------------------------------------
# JWT Utilities
# ---------------------------------------------------------------------------

def _as_utc(dt: Optional[datetime]) -> Optional[datetime]:
    if dt is None:
        return None
    return dt if dt.tzinfo is not None else dt.replace(tzinfo=timezone.utc)


def _ensure_tables(db: Session) -> None:
    try:
        bind = db.get_bind()
        if bind is not None:
            ensure_security_tables(bind)
    except Exception:
        pass


def _is_token_revoked(db: Session, jti: Optional[str]) -> bool:
    if not jti:
        return False
    _ensure_tables(db)
    return db.query(RevokedTokenModel).filter(RevokedTokenModel.jti == jti).first() is not None


def _revoke_token(
    db: Session,
    jti: Optional[str],
    token_type: str = "refresh",
    username: Optional[str] = None,
    expires_at: Optional[datetime] = None,
) -> None:
    if not jti:
        return
    _ensure_tables(db)
    existing = db.query(RevokedTokenModel).filter(RevokedTokenModel.jti == jti).first()
    if existing is None:
        db.add(
            RevokedTokenModel(
                jti=jti,
                token_type=token_type,
                username=username,
                expires_at=expires_at,
            )
        )


def _get_or_create_security_state(db: Session, username: str) -> UserSecurityStateModel:
    _ensure_tables(db)
    clean = username.strip().lower()
    state = db.query(UserSecurityStateModel).filter(UserSecurityStateModel.username == clean).first()
    if state is None:
        state = UserSecurityStateModel(username=clean)
        db.add(state)
        db.flush()
    return state


def _find_user_by_registered_email(db: Session, email: str) -> Optional[User]:
    return (
        db.query(User)
        .outerjoin(
            UserSecurityStateModel,
            func.lower(UserSecurityStateModel.username) == func.lower(User.username),
        )
        .filter(
            or_(
                func.lower(User.username) == email,
                func.lower(UserSecurityStateModel.officer_email) == email,
            )
        )
        .first()
    )


def _clear_password_reset_otp(state: UserSecurityStateModel) -> None:
    state.password_reset_otp_hash = None
    state.password_reset_otp_expires_at = None
    state.password_reset_otp_attempts = 0


def _build_user_profile(db: Session, user: User) -> UserProfile:
    state = None
    try:
        _ensure_tables(db)
        state = (
            db.query(UserSecurityStateModel)
            .filter(UserSecurityStateModel.username == user.username.strip().lower())
            .first()
        )
    except Exception:
        state = None

    return UserProfile(
        id=user.id or 1,
        username=user.username,
        role=user.role,
        email=state.officer_email if state else None,
        full_name=user.full_name,
        phone_number=user.phone_number,
        district=user.district,
        pseudonymous_id=user.pseudonymous_id,
        is_active=user.is_active,
        created_at=user.created_at.isoformat() if user.created_at else None,
        email_verified=bool(state.email_verified) if state else False,
        phone_verified=bool(state.phone_verified) if state else False,
        terms_accepted=bool(state.terms_accepted) if state else False,
        officer_verified=bool(state.officer_verified) if state else (user.role in ("officer", "admin")),
        consent_withdrawn=bool(state.consent_withdrawn) if state else False,
    )


def _enforce_officer_registration_status(db: Session, user: User) -> None:
    if user.role != "officer":
        return
    state = _get_or_create_security_state(db, user.username)
    if not state.officer_approval_required:
        return
    if not state.officer_approved:
        raise HTTPException(
            status_code=status.HTTP_403_FORBIDDEN,
            detail="Your officer account is waiting for administrator approval.",
        )
    if not state.officer_verified:
        raise HTTPException(
            status_code=status.HTTP_403_FORBIDDEN,
            detail="Verify the code sent to your email before signing in.",
        )


def _officer_registration_code_hash(email: str, code: str) -> str:
    message = f"officer-registration:{email.strip().lower()}:{code}".encode("utf-8")
    return hmac.new(SECRET_KEY.encode("utf-8"), message, hashlib.sha256).hexdigest()


def _password_reset_otp_hash(username: str, otp: str) -> str:
    message = f"password-reset:{username.strip().lower()}:{otp}".encode("utf-8")
    return hmac.new(SECRET_KEY.encode("utf-8"), message, hashlib.sha256).hexdigest()


def create_access_token(
    data: Dict[str, Any],
    expires_delta: Optional[timedelta] = None,
) -> str:
    """Creates a signed HS256 JWT access token (default 30 minutes)."""
    to_encode = data.copy()
    now = datetime.now(timezone.utc)
    expire = now + (expires_delta or timedelta(minutes=ACCESS_TOKEN_EXPIRE_MINUTES))
    to_encode.update({
        "exp": expire,
        "iat": now,
        "jti": uuid.uuid4().hex,
        "type": "access",
    })
    return jwt.encode(to_encode, SECRET_KEY, algorithm=ALGORITHM)


def create_refresh_token(
    data: Dict[str, Any],
    expires_delta: Optional[timedelta] = None,
) -> str:
    """Creates a signed HS256 JWT refresh token (default 7 days)."""
    to_encode = data.copy()
    now = datetime.now(timezone.utc)
    expire = now + (expires_delta or timedelta(days=REFRESH_TOKEN_EXPIRE_DAYS))
    to_encode.update({
        "exp": expire,
        "iat": now,
        "jti": uuid.uuid4().hex,
        "type": "refresh",
    })
    return jwt.encode(to_encode, SECRET_KEY, algorithm=ALGORITHM)


def create_password_reset_token(
    username: str,
    expires_minutes: int = RESET_TOKEN_EXPIRE_MINUTES,
) -> tuple[str, str, datetime]:
    """Creates a signed short-lived password reset token with unique jti."""
    now = datetime.now(timezone.utc)
    expire = now + timedelta(minutes=expires_minutes)
    jti = uuid.uuid4().hex
    token = jwt.encode(
        {
            "sub": username,
            "type": "password_reset",
            "jti": jti,
            "iat": now,
            "exp": expire,
        },
        SECRET_KEY,
        algorithm=ALGORITHM,
    )
    return token, jti, expire


def decode_token(token: str) -> Dict[str, Any]:
    """
    Decodes and validates a JWT token.
    Raises HTTPException 401 if invalid or expired.
    """
    try:
        payload = jwt.decode(token, SECRET_KEY, algorithms=[ALGORITHM])
        return payload
    except ExpiredSignatureError:
        raise HTTPException(
            status_code=status.HTTP_401_UNAUTHORIZED,
            detail="Token has expired",
            headers={"WWW-Authenticate": "Bearer"},
        )
    except JWTError:
        raise HTTPException(
            status_code=status.HTTP_401_UNAUTHORIZED,
            detail="Could not validate credentials",
            headers={"WWW-Authenticate": "Bearer"},
        )


# ---------------------------------------------------------------------------
# FastAPI RBAC Dependencies
# ---------------------------------------------------------------------------

def get_current_user(
    token: Optional[str] = Depends(oauth2_scheme),
    db: Session = Depends(get_db),
) -> User:
    """
    FastAPI dependency that extracts and verifies the bearer access token,
    and returns the authenticated User record from the database.
    """
    if not token:
        raise HTTPException(
            status_code=status.HTTP_401_UNAUTHORIZED,
            detail="Authentication token is required",
            headers={"WWW-Authenticate": "Bearer"},
        )

    payload = decode_token(token)
    token_type = payload.get("type")
    if token_type != "access":
        raise HTTPException(
            status_code=status.HTTP_401_UNAUTHORIZED,
            detail="Invalid token type: access token required",
            headers={"WWW-Authenticate": "Bearer"},
        )

    if _is_token_revoked(db, payload.get("jti")):
        raise HTTPException(
            status_code=status.HTTP_401_UNAUTHORIZED,
            detail="Token has been revoked",
            headers={"WWW-Authenticate": "Bearer"},
        )

    username = payload.get("sub")
    if not isinstance(username, str) or not username.strip():
        raise HTTPException(
            status_code=status.HTTP_401_UNAUTHORIZED,
            detail="Token payload missing subject identifier",
            headers={"WWW-Authenticate": "Bearer"},
        )

    user = db.query(User).filter(func.lower(User.username) == username.strip().lower()).first()
    if user is None:
        raise HTTPException(
            status_code=status.HTTP_401_UNAUTHORIZED,
            detail="User not found",
            headers={"WWW-Authenticate": "Bearer"},
        )

    if not user.is_active:
        raise HTTPException(
            status_code=status.HTTP_403_FORBIDDEN,
            detail="User account is deactivated",
        )

    _enforce_officer_registration_status(db, user)
    return user


class RoleChecker:
    """
    FastAPI dependency callable for role-based authorization.
    Allows users matching any of the specified roles (or 'admin').
    """
    def __init__(self, allowed_roles: Union[List[str], str]):
        if isinstance(allowed_roles, str):
            self.allowed_roles = [allowed_roles]
        else:
            self.allowed_roles = list(allowed_roles)

    def __call__(self, current_user: User = Depends(get_current_user)) -> User:
        if current_user.role not in self.allowed_roles and current_user.role != "admin":
            raise HTTPException(
                status_code=status.HTTP_403_FORBIDDEN,
                detail=f"Forbidden: role '{current_user.role}' not permitted for this resource. Required: {self.allowed_roles}",
            )
        return current_user


def require_role(role: Union[List[str], str]) -> RoleChecker:
    """Factory helper to construct role dependencies."""
    return RoleChecker(role)


# Predefined role dependencies for clean endpoint declarations
require_farmer = RoleChecker("farmer")
require_officer = RoleChecker("officer")
require_admin = RoleChecker("admin")
require_officer_or_admin = RoleChecker(["officer", "admin"])
require_authenticated = RoleChecker(["farmer", "officer", "admin"])


def get_current_farmer(user: User = Depends(require_farmer)) -> User:
    """Dependency specifically returning an authorized farmer User."""
    return user


def get_current_officer(user: User = Depends(require_officer)) -> User:
    """Dependency specifically returning an authorized officer User."""
    return user


def get_current_admin(user: User = Depends(require_admin)) -> User:
    """Dependency specifically returning an authorized admin User."""
    return user


# ---------------------------------------------------------------------------
# Auth Endpoints
# ---------------------------------------------------------------------------

@router.post(
    "/login",
    response_model=TokenPair,
    openapi_extra={
        "requestBody": {
            "content": {
                "application/json": {"schema": LoginRequest.model_json_schema()},
                "application/x-www-form-urlencoded": {
                    "schema": {
                        "type": "object",
                        "properties": {
                            "username": {"type": "string"},
                            "password": {"type": "string"},
                        },
                        "required": ["username", "password"],
                    }
                },
            }
        }
    },
)
async def login(
    request: Request,
    db: Session = Depends(get_db),
) -> TokenPair:
    """
    POST /api/auth/login
    Authenticates a user via JSON payload or OAuth2 form-data and returns
    a 30-minute access token and a 7-day refresh token.
    """
    username: Optional[str] = None
    password: Optional[str] = None

    content_type = request.headers.get("content-type", "").lower()
    if "application/x-www-form-urlencoded" in content_type or "multipart/form-data" in content_type:
        try:
            form = await request.form()
            raw_u = form.get("username") or form.get("email")
            raw_p = form.get("password")
            username = raw_u if isinstance(raw_u, str) else None
            password = raw_p if isinstance(raw_p, str) else None
        except Exception:
            pass
    else:
        try:
            body = await request.json()
            if isinstance(body, dict):
                raw_u = body.get("username") or body.get("email")
                raw_p = body.get("password")
                username = raw_u if isinstance(raw_u, str) else None
                password = raw_p if isinstance(raw_p, str) else None
        except Exception:
            try:
                form = await request.form()
                raw_u = form.get("username") or form.get("email")
                raw_p = form.get("password")
                username = raw_u if isinstance(raw_u, str) else None
                password = raw_p if isinstance(raw_p, str) else None
            except Exception:
                pass

    if not username or not password:
        raise HTTPException(
            status_code=status.HTTP_400_BAD_REQUEST,
            detail="Username and password are required",
        )

    clean_user = username.strip().lower()
    now = datetime.now(timezone.utc)
    sec_state = _get_or_create_security_state(db, clean_user)
    locked_until = _as_utc(sec_state.locked_until)
    if locked_until is not None:
        if locked_until > now:
            retry_after = max(1, int((locked_until - now).total_seconds()))
            raise HTTPException(
                status_code=status.HTTP_429_TOO_MANY_REQUESTS,
                detail=f"Account temporarily locked due to repeated failed attempts. Try again in {retry_after} seconds.",
                headers={"Retry-After": str(retry_after)},
            )
        sec_state.locked_until = None
        sec_state.failed_attempts = 0
        db.commit()

    user = db.query(User).filter(func.lower(User.username) == clean_user).first()
    stored_hash = (user.hashed_password or user.password_hash) if user else ""
    if not user or not verify_password(password, stored_hash):
        sec_state.failed_attempts = (sec_state.failed_attempts or 0) + 1
        sec_state.updated_at = now
        if sec_state.failed_attempts >= AUTH_LOCKOUT_THRESHOLD:
            sec_state.locked_until = now + timedelta(seconds=AUTH_LOCKOUT_SECONDS)
        db.commit()
        raise HTTPException(
            status_code=status.HTTP_401_UNAUTHORIZED,
            detail="Incorrect username or password",
            headers={"WWW-Authenticate": "Bearer"},
        )

    if not user.is_active:
        raise HTTPException(
            status_code=status.HTTP_403_FORBIDDEN,
            detail="User account is deactivated",
        )

    _enforce_officer_registration_status(db, user)

    if sec_state.failed_attempts or sec_state.locked_until is not None:
        sec_state.failed_attempts = 0
        sec_state.locked_until = None
        sec_state.updated_at = now
    user.last_login = now
    db.commit()

    # Token payload claims
    claims = {
        "sub": user.username,
        "role": user.role,
        "user_id": user.user_id,
        "id": user.id or 1,
        "name": user.full_name or user.username.split("@")[0],
        "district": user.district or "Anuradhapura",
        "pseudonymous_id": user.pseudonymous_id,
    }

    access_token = create_access_token(claims)
    refresh_token = create_refresh_token(claims)

    user_profile = _build_user_profile(db, user)

    return TokenPair(
        access_token=access_token,
        refresh_token=refresh_token,
        token_type="bearer",
        expires_in=ACCESS_TOKEN_EXPIRE_MINUTES * 60,
        user=user_profile,
    )


@router.post(
    "/register",
    response_model=Union[TokenPair, OfficerRegistrationPending],
    status_code=status.HTTP_201_CREATED,
)
def register(
    payload: RegisterRequest,
    db: Session = Depends(get_db),
) -> Union[TokenPair, OfficerRegistrationPending]:
    """
    POST /api/auth/register
    Farmers are signed in immediately; new officers must wait for admin approval
    and verify a code sent to their contact email.
    """
    from govisense.db.lookups import ensure_farmer_profile, ensure_officer

    role = payload.role.strip().lower()
    if role not in ("farmer", "officer"):
        raise HTTPException(status_code=400, detail="Role must be 'farmer' or 'officer'")

    if not payload.terms_accepted or not payload.privacy_accepted:
        raise HTTPException(
            status_code=status.HTTP_422_UNPROCESSABLE_ENTITY,
            detail="Acceptance of Terms of Use and Privacy Policy is required.",
        )
    _validate_new_password(payload.password)

    username = payload.username.strip()
    if db.query(User).filter(func.lower(User.username) == username.lower()).first():
        raise HTTPException(status_code=409, detail="That username is already registered")

    officer_email: Optional[str] = None
    if role == "officer":
        officer_email = (payload.email or "").strip().lower() or username.lower()
        if not re.fullmatch(r"[^@\s]+@[^@\s]+\.[^@\s]+", officer_email):
            raise HTTPException(status_code=422, detail="Officers must use a valid email address as their username")
        existing_email = (
            db.query(UserSecurityStateModel)
            .filter(
                UserSecurityStateModel.officer_approval_required.is_(True),
                func.lower(UserSecurityStateModel.officer_email) == officer_email,
            )
            .first()
        )
        if existing_email:
            raise HTTPException(status_code=409, detail="That contact email is already used for an officer registration")

    suffix = uuid.uuid4().hex[:8].upper()
    now = datetime.now(timezone.utc)
    try:
        if role == "farmer":
            fp = ensure_farmer_profile(db, pseudonymous_id=f"LK-FM-{suffix}", district=payload.district)
            user = User(username=username, password_hash=get_password_hash(payload.password),
                        role_code="farmer", pseudonymous_id=fp.pseudonymous_id,
                        full_name=payload.full_name.strip(), phone_number=payload.phone_number)
        else:
            off = ensure_officer(db, officer_id=f"OFF-{suffix}", name=payload.full_name.strip(),
                                 district=payload.district)
            user = User(username=username, password_hash=get_password_hash(payload.password),
                        role_code="officer", officer_id=off.officer_id,
                        full_name=payload.full_name.strip(), phone_number=payload.phone_number)
        db.add(user)
        db.flush()
        sec = _get_or_create_security_state(db, username)
        sec.terms_accepted = bool(payload.terms_accepted)
        sec.terms_accepted_at = now
        sec.privacy_accepted = bool(payload.privacy_accepted)
        sec.privacy_accepted_at = now
        if role == "officer":
            sec.officer_approval_required = True
            sec.officer_approved = False
            sec.officer_verified = False
            sec.officer_email = officer_email
        sec.updated_at = now
        db.commit()
        db.refresh(user)
    except HTTPException:
        raise
    except Exception:
        db.rollback()
        raise HTTPException(status_code=400, detail="Could not create account. Check the district and details.")

    if role == "officer":
        return OfficerRegistrationPending(
            status="pending_admin_approval",
            message="Your registration is submitted. You can sign in after an administrator approves it and you verify the email code.",
            username=user.username,
            email=officer_email or "",
        )

    claims = {
        "sub": user.username, "role": user.role, "user_id": user.user_id, "id": user.id or 1,
        "name": user.full_name or user.username, "district": user.district or payload.district,
        "pseudonymous_id": user.pseudonymous_id,
    }
    return TokenPair(
        access_token=create_access_token(claims),
        refresh_token=create_refresh_token(claims),
        token_type="bearer",
        expires_in=ACCESS_TOKEN_EXPIRE_MINUTES * 60,
        user=_build_user_profile(db, user),
    )


@router.post("/officer-registration/verify")
def verify_officer_registration(
    payload: OfficerCodeVerificationRequest,
    db: Session = Depends(get_db),
) -> Dict[str, str]:
    identifier = payload.email.strip().lower()
    state = (
        db.query(UserSecurityStateModel)
        .filter(
            UserSecurityStateModel.officer_approval_required.is_(True),
            or_(
                func.lower(UserSecurityStateModel.officer_email) == identifier,
                UserSecurityStateModel.username == identifier,
            ),
        )
        .first()
    )
    if state is None or not state.officer_approved or state.officer_verified:
        raise HTTPException(status_code=400, detail="The registration code is invalid or unavailable.")

    now = datetime.now(timezone.utc)
    expires_at = _as_utc(state.officer_registration_code_expires_at)
    if (
        not state.officer_registration_code_hash
        or expires_at is None
        or expires_at <= now
        or state.officer_registration_code_attempts >= AUTH_LOCKOUT_THRESHOLD
    ):
        raise HTTPException(status_code=400, detail="The registration code is expired or unavailable. Ask an administrator to resend it.")

    email = (state.officer_email or "").strip().lower()
    expected_hash = _officer_registration_code_hash(email, payload.code.strip())
    if not hmac.compare_digest(state.officer_registration_code_hash, expected_hash):
        state.officer_registration_code_attempts += 1
        state.updated_at = now
        db.commit()
        raise HTTPException(status_code=400, detail="The registration code is invalid.")

    state.officer_verified = True
    state.officer_registration_code_hash = None
    state.officer_registration_code_expires_at = None
    state.officer_registration_code_attempts = 0
    state.updated_at = now
    db.commit()
    return {"status": "verified"}


@router.get("/admin/officers/pending", response_model=List[PendingOfficerReview])
def list_pending_officer_registrations(
    _admin: User = Depends(require_admin),
    db: Session = Depends(get_db),
) -> List[PendingOfficerReview]:
    _ensure_tables(db)
    rows = (
        db.query(User, UserSecurityStateModel)
        .join(
            UserSecurityStateModel,
            func.lower(UserSecurityStateModel.username) == func.lower(User.username),
        )
        .filter(
            func.lower(User.role_code) == "officer",
            User.is_active.is_(True),
            UserSecurityStateModel.officer_approval_required.is_(True),
            UserSecurityStateModel.officer_verified.is_(False),
        )
        .order_by(
            UserSecurityStateModel.officer_approved.asc(),
            User.created_at.asc(),
            User.user_id.asc(),
        )
        .all()
    )
    return [
        PendingOfficerReview(
            username=user.username,
            full_name=user.full_name,
            email=state.officer_email or "",
            district=user.district,
            approved=bool(state.officer_approved),
            code_expires_at=state.officer_registration_code_expires_at,
        )
        for user, state in rows
    ]


@router.post("/admin/officers/{username}/approve")
def approve_officer_registration(
    username: str,
    _admin: User = Depends(require_admin),
    db: Session = Depends(get_db),
) -> Dict[str, str]:
    user = (
        db.query(User)
        .filter(
            func.lower(User.username) == username.strip().lower(),
            func.lower(User.role_code) == "officer",
            User.is_active.is_(True),
        )
        .first()
    )
    if user is None:
        raise HTTPException(status_code=404, detail="Officer registration not found.")

    state = _get_or_create_security_state(db, user.username)
    if not state.officer_approval_required or state.officer_verified:
        raise HTTPException(status_code=409, detail="This account does not require officer approval or is already verified.")
    if not state.officer_email:
        raise HTTPException(status_code=409, detail="This registration has no contact email.")

    code = f"{secrets.randbelow(1_000_000):06d}"
    now = datetime.now(timezone.utc)
    state.officer_approved = True
    state.officer_registration_code_hash = _officer_registration_code_hash(state.officer_email, code)
    state.officer_registration_code_expires_at = now + timedelta(
        minutes=OFFICER_REGISTRATION_CODE_EXPIRE_MINUTES
    )
    state.officer_registration_code_attempts = 0
    state.updated_at = now
    db.commit()

    try:
        send_officer_registration_code(
            state.officer_email,
            code,
            OFFICER_REGISTRATION_CODE_EXPIRE_MINUTES,
        )
    except EmailDeliveryError as exc:
        _logger.exception("Could not send officer registration code")
        raise HTTPException(
            status_code=status.HTTP_503_SERVICE_UNAVAILABLE,
            detail="Officer approved, but the email could not be sent. Check email delivery configuration and retry.",
        ) from exc

    return {"status": "code_sent"}


@router.post("/refresh", response_model=TokenPair)
async def refresh_token(
    request: Request,
    payload: Optional[RefreshRequest] = Body(default=None),
    db: Session = Depends(get_db),
) -> TokenPair:
    """
    POST /api/auth/refresh
    Accepts a valid unrevoked refresh token, rotates it, and issues a new token pair.
    """
    token_str: Optional[str] = None
    if payload and payload.refresh_token:
        token_str = payload.refresh_token
    else:
        auth_header = request.headers.get("Authorization", "")
        if auth_header.startswith("Bearer "):
            token_str = auth_header.replace("Bearer ", "", 1).strip()
        else:
            try:
                body = await request.json()
                if isinstance(body, dict) and isinstance(body.get("refresh_token"), str):
                    token_str = body["refresh_token"]
            except Exception:
                pass

    if not token_str:
        raise HTTPException(
            status_code=status.HTTP_400_BAD_REQUEST,
            detail="Refresh token is required",
        )

    decoded = decode_token(token_str)
    if decoded.get("type") != "refresh":
        raise HTTPException(
            status_code=status.HTTP_401_UNAUTHORIZED,
            detail="Invalid token type: refresh token required",
            headers={"WWW-Authenticate": "Bearer"},
        )

    jti = decoded.get("jti")
    if _is_token_revoked(db, jti):
        raise HTTPException(
            status_code=status.HTTP_401_UNAUTHORIZED,
            detail="Refresh token has been revoked",
            headers={"WWW-Authenticate": "Bearer"},
        )

    username = decoded.get("sub")
    if not isinstance(username, str) or not username.strip():
        raise HTTPException(
            status_code=status.HTTP_401_UNAUTHORIZED,
            detail="Invalid token: missing subject",
            headers={"WWW-Authenticate": "Bearer"},
        )

    user = db.query(User).filter(func.lower(User.username) == username.strip().lower()).first()
    if not user:
        raise HTTPException(
            status_code=status.HTTP_401_UNAUTHORIZED,
            detail="User not found",
            headers={"WWW-Authenticate": "Bearer"},
        )

    if not user.is_active:
        raise HTTPException(
            status_code=status.HTTP_403_FORBIDDEN,
            detail="User account is deactivated",
        )

    _enforce_officer_registration_status(db, user)

    # Rotate refresh token: revoke the spent refresh token
    exp_ts = decoded.get("exp")
    exp_dt = datetime.fromtimestamp(exp_ts, tz=timezone.utc) if isinstance(exp_ts, (int, float)) else None
    _revoke_token(db, jti, token_type="refresh", username=user.username, expires_at=exp_dt)
    db.commit()

    claims = {
        "sub": user.username,
        "role": user.role,
        "user_id": user.user_id,
        "id": user.id or 1,
        "name": user.full_name or user.username.split("@")[0],
        "district": user.district or "Anuradhapura",
        "pseudonymous_id": user.pseudonymous_id,
    }

    new_access_token = create_access_token(claims)
    new_refresh_token = create_refresh_token(claims)

    return TokenPair(
        access_token=new_access_token,
        refresh_token=new_refresh_token,
        token_type="bearer",
        expires_in=ACCESS_TOKEN_EXPIRE_MINUTES * 60,
        user=_build_user_profile(db, user),
    )


@router.post("/logout")
def logout_session(
    payload: Optional[LogoutRequest] = Body(default=None),
    token: Optional[str] = Depends(oauth2_scheme),
    db: Session = Depends(get_db),
) -> Dict[str, str]:
    """
    POST /api/auth/logout
    Revokes active access and refresh tokens so they cannot be reused.
    """
    revoked_count = 0
    for candidate, default_type in ((token, "access"), (payload.refresh_token if payload else None, "refresh")):
        if not candidate:
            continue
        try:
            decoded = jwt.decode(candidate, SECRET_KEY, algorithms=[ALGORITHM])
            exp_ts = decoded.get("exp")
            exp_dt = datetime.fromtimestamp(exp_ts, tz=timezone.utc) if isinstance(exp_ts, (int, float)) else None
            _revoke_token(
                db,
                decoded.get("jti"),
                token_type=decoded.get("type", default_type),
                username=decoded.get("sub"),
                expires_at=exp_dt,
            )
            revoked_count += 1
        except Exception:
            pass
    db.commit()
    return {"status": "LOGGED_OUT", "revoked_tokens": str(revoked_count)}


@router.post("/forgot-password")
def forgot_password(
    payload: ForgotPasswordRequest,
    db: Session = Depends(get_db),
) -> Dict[str, Any]:
    """
    POST /api/auth/forgot-password
    Sends a short-lived reset code to the account's registered email address.
    """
    email = payload.email.strip().lower()
    if not re.fullmatch(r"[^@\s]+@[^@\s]+\.[^@\s]+", email):
        raise HTTPException(status_code=422, detail="Enter a valid registered email address.")
    if not is_email_delivery_configured():
        raise HTTPException(
            status_code=503,
            detail="Password recovery email is temporarily unavailable.",
        )

    user = _find_user_by_registered_email(db, email)
    if user and user.is_active:
        sec = _get_or_create_security_state(db, user.username)
        otp = f"{secrets.randbelow(1_000_000):06d}"
        now = datetime.now(timezone.utc)
        sec.password_reset_otp_hash = _password_reset_otp_hash(user.username, otp)
        sec.password_reset_otp_expires_at = now + timedelta(
            minutes=PASSWORD_RESET_OTP_EXPIRE_MINUTES
        )
        sec.password_reset_otp_attempts = 0
        sec.reset_token_jti = None
        sec.reset_expires_at = None
        sec.updated_at = now
        db.commit()

        try:
            send_password_reset_code(
                email,
                otp,
                PASSWORD_RESET_OTP_EXPIRE_MINUTES,
            )
        except EmailDeliveryError as exc:
            _clear_password_reset_otp(sec)
            sec.updated_at = datetime.now(timezone.utc)
            db.commit()
            _logger.exception("Password reset email delivery failed.")
            raise HTTPException(
                status_code=503,
                detail="Password recovery email is temporarily unavailable. Please try again later.",
            ) from exc

    return {
        "status": "RESET_REQUESTED",
        "expires_in_seconds": PASSWORD_RESET_OTP_EXPIRE_MINUTES * 60,
        "message": "If an active account with that registered email exists, a reset code will be sent.",
    }


@router.post("/verify-password-reset-otp")
def verify_password_reset_otp(
    payload: VerifyPasswordResetOTPRequest,
    db: Session = Depends(get_db),
) -> Dict[str, Any]:
    email = payload.email.strip().lower()
    otp = payload.otp.strip()
    if not re.fullmatch(r"\d{6}", otp):
        raise HTTPException(status_code=422, detail="Enter the 6-digit reset code.")

    user = _find_user_by_registered_email(db, email)
    if user is None or not user.is_active:
        raise HTTPException(status_code=400, detail="The reset code is invalid or expired.")

    sec = (
        db.query(UserSecurityStateModel)
        .filter(func.lower(UserSecurityStateModel.username) == user.username.strip().lower())
        .with_for_update()
        .first()
    )
    if sec is None or not sec.password_reset_otp_hash:
        raise HTTPException(status_code=400, detail="The reset code is invalid or expired.")

    now = datetime.now(timezone.utc)
    expires_at = _as_utc(sec.password_reset_otp_expires_at)
    if expires_at is None or expires_at <= now:
        _clear_password_reset_otp(sec)
        sec.updated_at = now
        db.commit()
        raise HTTPException(status_code=400, detail="The reset code is invalid or expired.")
    if sec.password_reset_otp_attempts >= PASSWORD_RESET_MAX_ATTEMPTS:
        _clear_password_reset_otp(sec)
        sec.updated_at = now
        db.commit()
        raise HTTPException(status_code=429, detail="Too many incorrect codes. Request a new reset code.")

    expected_hash = _password_reset_otp_hash(user.username, otp)
    if not hmac.compare_digest(sec.password_reset_otp_hash, expected_hash):
        sec.password_reset_otp_attempts += 1
        if sec.password_reset_otp_attempts >= PASSWORD_RESET_MAX_ATTEMPTS:
            _clear_password_reset_otp(sec)
            sec.updated_at = now
            db.commit()
            raise HTTPException(status_code=429, detail="Too many incorrect codes. Request a new reset code.")
        sec.updated_at = now
        db.commit()
        raise HTTPException(status_code=400, detail="The reset code is invalid or expired.")

    reset_token, jti, grant_expires_at = create_password_reset_token(
        user.username,
        expires_minutes=PASSWORD_RESET_GRANT_EXPIRE_MINUTES,
    )
    _clear_password_reset_otp(sec)
    sec.reset_token_jti = jti
    sec.reset_expires_at = grant_expires_at
    sec.updated_at = now
    db.commit()
    return {
        "status": "OTP_VERIFIED",
        "reset_token": reset_token,
        "expires_in_seconds": PASSWORD_RESET_GRANT_EXPIRE_MINUTES * 60,
    }


@router.post("/reset-password")
def reset_password(
    payload: ResetPasswordRequest,
    db: Session = Depends(get_db),
) -> Dict[str, str]:
    """
    POST /api/auth/reset-password
    Verifies a short-lived single-use reset token and updates password_hash.
    """
    if payload.new_password != payload.confirm_password:
        raise HTTPException(status_code=422, detail="Passwords do not match.")

    try:
        decoded = jwt.decode(payload.token, SECRET_KEY, algorithms=[ALGORITHM])
    except ExpiredSignatureError:
        raise HTTPException(status_code=400, detail="Password reset link has expired.")
    except JWTError:
        raise HTTPException(status_code=400, detail="Invalid password reset link.")

    if decoded.get("type") != "password_reset":
        raise HTTPException(status_code=400, detail="Invalid password reset token type.")

    jti = decoded.get("jti")
    username = decoded.get("sub")
    if not isinstance(jti, str) or not isinstance(username, str) or not username.strip() or _is_token_revoked(db, jti):
        raise HTTPException(status_code=400, detail="Password reset link is invalid or has already been used.")

    _validate_new_password(payload.new_password)

    user = db.query(User).filter(func.lower(User.username) == username.strip().lower()).first()
    if not user or not user.is_active:
        raise HTTPException(status_code=400, detail="Invalid password reset request.")

    sec = _get_or_create_security_state(db, user.username)
    now = datetime.now(timezone.utc)
    reset_exp = _as_utc(sec.reset_expires_at)
    if sec.reset_token_jti != jti or (reset_exp is not None and reset_exp < now):
        raise HTTPException(status_code=400, detail="Password reset link has expired, been superseded, or already used.")

    user.password_hash = get_password_hash(payload.new_password)
    user.updated_at = now
    sec.reset_token_jti = None
    sec.reset_expires_at = None
    _clear_password_reset_otp(sec)
    sec.failed_attempts = 0
    sec.locked_until = None
    sec.updated_at = now
    _revoke_token(db, jti, token_type="password_reset", username=user.username, expires_at=now)
    db.commit()
    return {"status": "PASSWORD_RESET"}


@router.post("/change-password")
def change_password(
    payload: ChangePasswordRequest,
    current_user: User = Depends(get_current_user),
    db: Session = Depends(get_db),
) -> Dict[str, str]:
    """
    POST /api/auth/change-password
    Allows an authenticated user to change their password from Profile.
    """
    stored_hash = current_user.hashed_password or current_user.password_hash
    if not verify_password(payload.current_password, stored_hash):
        raise HTTPException(status_code=401, detail="Current password is incorrect.")
    if payload.current_password == payload.new_password:
        raise HTTPException(status_code=400, detail="New password must be different from your current password.")
    _validate_new_password(payload.new_password)

    now = datetime.now(timezone.utc)
    current_user.password_hash = get_password_hash(payload.new_password)
    current_user.updated_at = now
    sec = _get_or_create_security_state(db, current_user.username)
    sec.reset_token_jti = None
    sec.reset_expires_at = None
    _clear_password_reset_otp(sec)
    sec.failed_attempts = 0
    sec.locked_until = None
    sec.updated_at = now
    db.commit()
    return {"status": "PASSWORD_CHANGED"}


@router.post("/verify/request")
def request_verification(
    payload: VerificationRequestPayload,
    token: Optional[str] = Depends(oauth2_scheme),
    db: Session = Depends(get_db),
) -> Dict[str, Any]:
    """
    POST /api/auth/verify/request
    Generates a 6-digit verification code for email or phone verification.
    """
    target_username = payload.username.strip() if payload.username else None
    if not target_username and token:
        decoded = decode_token(token)
        if _is_token_revoked(db, decoded.get("jti")):
            raise HTTPException(status_code=status.HTTP_401_UNAUTHORIZED, detail="Token has been revoked")
        raw_sub = decoded.get("sub")
        target_username = raw_sub if isinstance(raw_sub, str) else None
    if not target_username:
        raise HTTPException(status_code=400, detail="Username or authentication token required.")

    channel = payload.channel.strip().lower()
    if channel not in ("email", "phone"):
        raise HTTPException(status_code=400, detail="Channel must be 'email' or 'phone'.")

    user = db.query(User).filter(func.lower(User.username) == target_username.lower()).first()
    code: Optional[str] = None
    expires_in = RESET_TOKEN_EXPIRE_MINUTES * 60
    if user and user.is_active:
        code = f"{secrets.randbelow(1000000):06d}"
        sec = _get_or_create_security_state(db, user.username)
        sec.verification_code_hash = hashlib.sha256(code.encode("utf-8")).hexdigest()
        sec.verification_channel = channel
        sec.verification_expires_at = datetime.now(timezone.utc) + timedelta(minutes=RESET_TOKEN_EXPIRE_MINUTES)
        sec.updated_at = datetime.now(timezone.utc)
        db.commit()

    resp: Dict[str, Any] = {
        "status": "VERIFICATION_SENT",
        "channel": channel,
        "expires_in_seconds": expires_in,
    }
    if _ENV != "production" and code is not None:
        resp["verification_code"] = code
    return resp


@router.post("/verify/confirm")
def confirm_verification(
    payload: VerificationConfirmPayload,
    token: Optional[str] = Depends(oauth2_scheme),
    db: Session = Depends(get_db),
) -> Dict[str, Any]:
    """
    POST /api/auth/verify/confirm
    Validates a 6-digit verification code and marks email or phone as verified.
    """
    target_username = payload.username.strip() if payload.username else None
    if not target_username and token:
        decoded = decode_token(token)
        if _is_token_revoked(db, decoded.get("jti")):
            raise HTTPException(status_code=status.HTTP_401_UNAUTHORIZED, detail="Token has been revoked")
        raw_sub = decoded.get("sub")
        target_username = raw_sub if isinstance(raw_sub, str) else None
    if not target_username:
        raise HTTPException(status_code=400, detail="Username or authentication token required.")

    user = db.query(User).filter(func.lower(User.username) == target_username.lower()).first()
    if not user or not user.is_active:
        raise HTTPException(status_code=400, detail="No active verification request found.")

    sec = _get_or_create_security_state(db, user.username)
    now = datetime.now(timezone.utc)
    exp = _as_utc(sec.verification_expires_at)
    if not sec.verification_code_hash or exp is None:
        raise HTTPException(status_code=400, detail="No active verification request found.")

    if sec.verification_channel and payload.channel.strip().lower() != sec.verification_channel.lower():
        raise HTTPException(status_code=400, detail="Verification channel does not match active request.")

    if exp < now:
        raise HTTPException(status_code=400, detail="Verification code has expired.")

    submitted_hash = hashlib.sha256(payload.code.strip().encode("utf-8")).hexdigest()
    if not hmac.compare_digest(submitted_hash, sec.verification_code_hash):
        sec.failed_attempts = (sec.failed_attempts or 0) + 1
        sec.updated_at = now
        if sec.failed_attempts >= AUTH_LOCKOUT_THRESHOLD:
            sec.verification_code_hash = None
            sec.verification_expires_at = None
            db.commit()
            raise HTTPException(status_code=429, detail="Too many invalid verification attempts. Request a new code.")
        db.commit()
        raise HTTPException(status_code=400, detail="Invalid verification code.")

    channel = (sec.verification_channel or payload.channel).lower()
    if channel == "phone":
        sec.phone_verified = True
    else:
        sec.email_verified = True
    sec.verification_code_hash = None
    sec.verification_expires_at = None
    sec.failed_attempts = 0
    sec.updated_at = now
    db.commit()
    return {
        "status": "VERIFIED",
        "channel": channel,
        "email_verified": bool(sec.email_verified),
        "phone_verified": bool(sec.phone_verified),
    }


@router.post("/consent/withdraw")
def withdraw_consent(
    current_user: User = Depends(get_current_user),
    db: Session = Depends(get_db),
) -> Dict[str, Any]:
    """
    POST /api/auth/consent/withdraw
    Allows user to withdraw telemetry/data-sharing consent from Profile.
    """
    now = datetime.now(timezone.utc)
    sec = _get_or_create_security_state(db, current_user.username)
    sec.consent_withdrawn = True
    sec.consent_withdrawn_at = now
    sec.updated_at = now
    if current_user.pseudonymous_id:
        fp = (
            db.query(FarmerProfileModel)
            .filter(FarmerProfileModel.pseudonymous_id == current_user.pseudonymous_id)
            .first()
        )
        if fp is not None:
            fp.consent_given = False
    db.commit()
    return {"status": "CONSENT_WITHDRAWN", "consent_withdrawn": True}


@router.post("/account/deactivate")
@router.delete("/account")
def deactivate_account(
    payload: Optional[DeactivateAccountRequest] = Body(default=None),
    token: Optional[str] = Depends(oauth2_scheme),
    current_user: User = Depends(get_current_user),
    db: Session = Depends(get_db),
) -> Dict[str, str]:
    """
    POST /api/auth/account/deactivate or DELETE /api/auth/account
    Deactivates account, optionally withdraws farmer consent, and revokes active token.
    """
    if payload and payload.password:
        stored_hash = current_user.hashed_password or current_user.password_hash
        if not verify_password(payload.password, stored_hash):
            raise HTTPException(status_code=401, detail="Password verification failed.")
    elif payload is not None and not payload.confirm:
        raise HTTPException(status_code=400, detail="Explicit confirmation required.")

    now = datetime.now(timezone.utc)
    current_user.is_active = False
    current_user.updated_at = now

    sec = _get_or_create_security_state(db, current_user.username)
    if payload is None or payload.withdraw_consent:
        sec.consent_withdrawn = True
        sec.consent_withdrawn_at = now
        if current_user.pseudonymous_id:
            fp = (
                db.query(FarmerProfileModel)
                .filter(FarmerProfileModel.pseudonymous_id == current_user.pseudonymous_id)
                .first()
            )
            if fp is not None:
                fp.consent_given = False
    sec.reset_token_jti = None
    sec.reset_expires_at = None
    _clear_password_reset_otp(sec)
    sec.verification_code_hash = None
    sec.verification_expires_at = None
    sec.updated_at = now

    if token:
        try:
            decoded = jwt.decode(token, SECRET_KEY, algorithms=[ALGORITHM])
            _revoke_token(db, decoded.get("jti"), token_type="access", username=current_user.username, expires_at=now)
        except Exception:
            pass
    db.commit()
    return {"status": "ACCOUNT_DEACTIVATED"}


@router.get("/me", response_model=UserProfile)
def get_me(
    current_user: User = Depends(get_current_user),
    db: Session = Depends(get_db),
) -> UserProfile:
    """
    GET /api/auth/me
    Returns profile information for the currently authenticated user.
    """
    return _build_user_profile(db, current_user)
