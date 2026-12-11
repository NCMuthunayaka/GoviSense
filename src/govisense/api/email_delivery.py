"""Server-side delivery for account emails through Resend or SMTP."""

from __future__ import annotations

import json
import os
import smtplib
import ssl
import urllib.error
import urllib.request
from email.message import EmailMessage


class EmailDeliveryError(RuntimeError):
    """Raised when the configured email provider cannot deliver a message."""


def _clean_env(name: str) -> str:
    value = os.getenv(name, "").strip()
    if len(value) >= 2 and value[0] == value[-1] and value[0] in ('"', "'"):
        value = value[1:-1].strip()
    return value


def is_email_delivery_configured() -> bool:
    if _clean_env("RESEND_API_KEY"):
        return bool(_clean_env("EMAIL_FROM"))
    return bool(_clean_env("SMTP_HOST") and _clean_env("SMTP_FROM"))


def send_officer_registration_code(
    recipient: str,
    code: str,
    expires_in_minutes: int,
) -> None:
    message = _build_message(
        recipient,
        "Your GoviSense officer registration code",
        "Your officer registration has been approved.\n\n"
        "Enter this one-time code in GoviSense to verify your account:\n\n"
        f"{code}\n\n"
        f"The code expires in {expires_in_minutes} minutes. "
        "If you did not request this, you can ignore this message.",
    )
    _send_message(message)


def send_password_reset_code(
    recipient: str,
    reset_code: str,
    expires_in_minutes: int,
) -> None:
    message = _build_message(
        recipient,
        "Reset your GoviSense password",
        "A password reset was requested for your GoviSense account.\n\n"
        "Enter this one-time verification code in GoviSense:\n\n"
        f"{reset_code}\n\n"
        f"The code expires in {expires_in_minutes} minutes. "
        "If you did not request this, you can ignore this message.",
    )
    _send_message(message)


def _build_message(recipient: str, subject: str, body: str) -> EmailMessage:
    resend_api_key = _clean_env("RESEND_API_KEY")
    sender = (
        _clean_env("EMAIL_FROM")
        if resend_api_key
        else _clean_env("SMTP_FROM")
    )
    if not sender:
        sender_name = "EMAIL_FROM" if resend_api_key else "SMTP_FROM"
        raise EmailDeliveryError(f"{sender_name} must be configured.")

    message = EmailMessage()
    message["Subject"] = subject
    message["From"] = sender
    message["To"] = recipient
    message.set_content(body)
    return message


def _send_message(message: EmailMessage) -> None:
    resend_api_key = _clean_env("RESEND_API_KEY")
    if resend_api_key:
        _send_with_resend(message, resend_api_key)
        return
    _send_with_smtp(message)


def _send_with_resend(message: EmailMessage, api_key: str) -> None:
    sender = _clean_env("EMAIL_FROM")
    if not sender:
        raise EmailDeliveryError("EMAIL_FROM must be configured when using Resend.")

    payload = {
        "from": sender,
        "to": [message["To"]],
        "subject": message["Subject"],
        "text": message.get_content(),
    }
    request = urllib.request.Request(
        "https://api.resend.com/emails",
        data=json.dumps(payload).encode("utf-8"),
        headers={
            "Authorization": f"Bearer {api_key}",
            "Content-Type": "application/json",
            "Accept": "application/json",
            "User-Agent": "GoviSense/1.0",
        },
        method="POST",
    )
    try:
        with urllib.request.urlopen(request, timeout=15) as response:
            if response.status < 200 or response.status >= 300:
                raise EmailDeliveryError(
                    f"Resend email delivery failed (HTTP {response.status})."
                )
    except urllib.error.HTTPError as exc:
        response_body = exc.read().decode("utf-8", errors="replace")
        try:
            error_details = json.loads(response_body)
        except json.JSONDecodeError:
            error_details = {}
        if not isinstance(error_details, dict):
            error_details = {}

        provider_error = " ".join(
            value.strip()
            for value in (
                error_details.get("name"),
                error_details.get("message"),
            )
            if isinstance(value, str) and value.strip()
        )[:500]
        if not provider_error and response_body.strip():
            provider_error = " ".join(response_body.split())[:500]
        detail = f": {provider_error}" if provider_error else ""
        raise EmailDeliveryError(
            f"Resend email delivery failed (HTTP {exc.code}){detail}."
        ) from exc
    except (urllib.error.URLError, OSError, TimeoutError) as exc:
        raise EmailDeliveryError("Could not connect to the Resend email service.") from exc


def _send_with_smtp(message: EmailMessage) -> None:
    host = _clean_env("SMTP_HOST")
    if not host or not _clean_env("SMTP_FROM"):
        raise EmailDeliveryError("SMTP_HOST and SMTP_FROM must be configured.")

    username = _clean_env("SMTP_USERNAME")
    password = os.getenv("SMTP_PASSWORD", "")
    if bool(username) != bool(password):
        raise EmailDeliveryError("SMTP_USERNAME and SMTP_PASSWORD must be configured together.")

    try:
        port = int(os.getenv("SMTP_PORT", "587"))
    except ValueError as exc:
        raise EmailDeliveryError("SMTP_PORT must be a valid port number.") from exc
    use_ssl = os.getenv("SMTP_USE_SSL", "false").strip().lower() in {"1", "true", "yes"}
    use_starttls = os.getenv("SMTP_USE_TLS", "true").strip().lower() in {"1", "true", "yes"}
    if use_ssl and use_starttls:
        raise EmailDeliveryError("Configure either SMTP_USE_SSL or SMTP_USE_TLS, not both.")

    try:
        if use_ssl:
            with smtplib.SMTP_SSL(
                host,
                port,
                timeout=15,
                context=ssl.create_default_context(),
            ) as smtp:
                if username:
                    smtp.login(username, password)
                smtp.send_message(message)
            return

        with smtplib.SMTP(host, port, timeout=15) as smtp:
            if use_starttls:
                smtp.starttls(context=ssl.create_default_context())
            if username:
                smtp.login(username, password)
            smtp.send_message(message)
    except (OSError, smtplib.SMTPException) as exc:
        raise EmailDeliveryError("SMTP email delivery failed.") from exc
