"""Server-side SMTP delivery for account emails."""

from __future__ import annotations

import os
import smtplib
import ssl
from email.message import EmailMessage


class EmailDeliveryError(RuntimeError):
    """Raised when the configured SMTP server cannot deliver a message."""


def send_officer_registration_code(
    recipient: str,
    code: str,
    expires_in_minutes: int,
) -> None:
    host = os.getenv("SMTP_HOST", "").strip()
    sender = os.getenv("SMTP_FROM", "").strip()
    if not host or not sender:
        raise EmailDeliveryError("SMTP_HOST and SMTP_FROM must be configured.")

    username = os.getenv("SMTP_USERNAME", "").strip()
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

    message = EmailMessage()
    message["Subject"] = "Your GoviSense officer registration code"
    message["From"] = sender
    message["To"] = recipient
    message.set_content(
        f"Your officer registration has been approved.\n\n"
        f"Enter this one-time code in GoviSense to verify your account:\n\n"
        f"{code}\n\n"
        f"The code expires in {expires_in_minutes} minutes. "
        "If you did not request this, you can ignore this message."
    )

    _send_message(message, host, port, username, password, use_ssl, use_starttls)


def send_password_reset_token(
    recipient: str,
    reset_token: str,
    expires_in_minutes: int,
) -> None:
    host = os.getenv("SMTP_HOST", "").strip()
    sender = os.getenv("SMTP_FROM", "").strip()
    if not host or not sender:
        raise EmailDeliveryError("SMTP_HOST and SMTP_FROM must be configured.")

    username = os.getenv("SMTP_USERNAME", "").strip()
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

    message = EmailMessage()
    message["Subject"] = "Reset your GoviSense password"
    message["From"] = sender
    message["To"] = recipient
    message.set_content(
        "A password reset was requested for your GoviSense account.\n\n"
        "Copy this one-time reset token into the GoviSense password reset form:\n\n"
        f"{reset_token}\n\n"
        f"The token expires in {expires_in_minutes} minutes and can only be used once. "
        "If you did not request this, you can ignore this message."
    )

    _send_message(message, host, port, username, password, use_ssl, use_starttls)


def _send_message(
    message: EmailMessage,
    host: str,
    port: int,
    username: str,
    password: str,
    use_ssl: bool,
    use_starttls: bool,
) -> None:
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
