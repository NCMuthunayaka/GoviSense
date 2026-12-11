import json
import os
import unittest
from io import BytesIO
from unittest.mock import MagicMock, patch
from urllib.error import HTTPError

from govisense.api.email_delivery import (
    EmailDeliveryError,
    is_email_delivery_configured,
    send_password_reset_code,
)


class EmailDeliveryTests(unittest.TestCase):
    def test_resend_sends_email_with_configured_sender(self):
        response = MagicMock()
        response.__enter__.return_value.status = 200
        environment = {
            "RESEND_API_KEY": "re_test_key",
            "EMAIL_FROM": "noreply@example.test",
            "SMTP_HOST": "smtp.example.test",
            "SMTP_FROM": "smtp@example.test",
        }
        with (
            patch.dict(os.environ, environment, clear=True),
            patch("govisense.api.email_delivery.urllib.request.urlopen", return_value=response) as urlopen,
            patch("govisense.api.email_delivery._send_with_smtp") as send_smtp,
        ):
            send_password_reset_code("user@example.test", "012345", 5)

        request = urlopen.call_args.args[0]
        payload = json.loads(request.data)
        self.assertEqual(request.full_url, "https://api.resend.com/emails")
        self.assertEqual(request.get_header("Authorization"), "Bearer re_test_key")
        self.assertEqual(request.get_header("Accept"), "application/json")
        self.assertEqual(request.get_header("User-agent"), "GoviSense/1.0")
        self.assertEqual(payload["from"], "noreply@example.test")
        self.assertEqual(payload["to"], ["user@example.test"])
        self.assertIn("012345", payload["text"])
        send_smtp.assert_not_called()

    def test_resend_strips_accidental_surrounding_quotes_in_env_values(self):
        response = MagicMock()
        response.__enter__.return_value.status = 200
        environment = {
            "RESEND_API_KEY": '"re_quoted_key"',
            "EMAIL_FROM": '"noreply@example.test"',
        }
        with (
            patch.dict(os.environ, environment, clear=True),
            patch("govisense.api.email_delivery.urllib.request.urlopen", return_value=response) as urlopen,
        ):
            self.assertTrue(is_email_delivery_configured())
            send_password_reset_code("user@example.test", "012345", 5)

        request = urlopen.call_args.args[0]
        payload = json.loads(request.data)
        self.assertEqual(request.get_header("Authorization"), "Bearer re_quoted_key")
        self.assertEqual(payload["from"], "noreply@example.test")

    def test_resend_plain_text_error_body_is_reported(self):
        response_error = HTTPError(
            "https://api.resend.com/emails",
            403,
            "Forbidden",
            {},
            BytesIO(b"error code: 1010"),
        )
        with (
            patch.dict(
                os.environ,
                {"RESEND_API_KEY": "re_test_key", "EMAIL_FROM": "noreply@example.test"},
                clear=True,
            ),
            patch(
                "govisense.api.email_delivery.urllib.request.urlopen",
                side_effect=response_error,
            ),
        ):
            with self.assertRaisesRegex(EmailDeliveryError, "HTTP 403.*error code: 1010"):
                send_password_reset_code("user@example.test", "012345", 5)

    def test_resend_rejection_is_reported_without_smtp_fallback(self):
        response_error = HTTPError(
            "https://api.resend.com/emails",
            403,
            "Forbidden",
            {},
            BytesIO(
                b'{"name":"restricted_api_key",'
                b'"message":"This key cannot send from this domain"}'
            ),
        )
        with (
            patch.dict(
                os.environ,
                {"RESEND_API_KEY": "re_test_key", "EMAIL_FROM": "noreply@example.test"},
                clear=True,
            ),
            patch(
                "govisense.api.email_delivery.urllib.request.urlopen",
                side_effect=response_error,
            ),
            patch("govisense.api.email_delivery._send_with_smtp") as send_smtp,
        ):
            with self.assertRaisesRegex(
                EmailDeliveryError,
                "HTTP 403.*restricted_api_key.*cannot send from this domain",
            ):
                send_password_reset_code("user@example.test", "012345", 5)

        send_smtp.assert_not_called()

    def test_resend_rejection_without_response_body_reports_status(self):
        response_error = HTTPError(
            "https://api.resend.com/emails",
            401,
            "Unauthorized",
            {},
            None,
        )
        with (
            patch.dict(
                os.environ,
                {"RESEND_API_KEY": "re_invalid", "EMAIL_FROM": "noreply@example.test"},
                clear=True,
            ),
            patch(
                "govisense.api.email_delivery.urllib.request.urlopen",
                side_effect=response_error,
            ),
            patch("govisense.api.email_delivery._send_with_smtp") as send_smtp,
        ):
            with self.assertRaisesRegex(EmailDeliveryError, "HTTP 401"):
                send_password_reset_code("user@example.test", "012345", 5)

        send_smtp.assert_not_called()

    def test_smtp_is_used_when_resend_is_not_configured(self):
        with (
            patch.dict(
                os.environ,
                {
                    "SMTP_HOST": "smtp.example.test",
                    "SMTP_FROM": "noreply@example.test",
                },
                clear=True,
            ),
            patch("govisense.api.email_delivery._send_with_smtp") as send_smtp,
        ):
            self.assertTrue(is_email_delivery_configured())
            send_password_reset_code("user@example.test", "012345", 5)

        send_smtp.assert_called_once()

    def test_resend_requires_sender_and_is_selected_when_key_exists(self):
        with patch.dict(os.environ, {"RESEND_API_KEY": "re_test_key"}, clear=True):
            self.assertFalse(is_email_delivery_configured())
            with self.assertRaisesRegex(EmailDeliveryError, "EMAIL_FROM"):
                send_password_reset_code("user@example.test", "012345", 5)


if __name__ == "__main__":
    unittest.main()
