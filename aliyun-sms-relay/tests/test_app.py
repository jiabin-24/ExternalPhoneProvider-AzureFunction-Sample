import json
import logging
import unittest
from datetime import datetime, timedelta, timezone
from types import SimpleNamespace
from unittest.mock import Mock, patch

import jwt
from alibabacloud_tea_openapi.exceptions import ThrottlingException
from cryptography.hazmat.primitives.asymmetric import rsa

from app import Settings, SmsSender, TokenVerifier, _phone_for_product, create_app

TENANT = "11111111-1111-1111-1111-111111111111"
AUDIENCE = "22222222-2222-2222-2222-222222222222"
CLIENT = "33333333-3333-3333-3333-333333333333"
OBJECT = "44444444-4444-4444-4444-444444444444"


def settings(product="sms"):
    return Settings(TENANT, AUDIENCE, CLIENT, OBJECT, product, "test-sign", "test-template",
                    "test-key-id", "test-key-secret", None)


class RelayTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.key = rsa.generate_private_key(public_exponent=65537, key_size=2048)
        cls.other_key = rsa.generate_private_key(public_exponent=65537, key_size=2048)

    def setUp(self):
        self.verifier = TokenVerifier(settings())
        self.verifier.keys = Mock()
        self.verifier.keys.get_signing_key_from_jwt.return_value = SimpleNamespace(key=self.key.public_key())
        self.send = Mock(return_value=True)
        self.client = create_app(settings(), self.verifier.verify, self.send).test_client()

    def token(self, changes=None, key=None):
        claims = {
            "iss": f"https://login.microsoftonline.com/{TENANT}/v2.0",
            "aud": AUDIENCE,
            "exp": datetime.now(timezone.utc) + timedelta(minutes=5),
            "tid": TENANT,
            "oid": OBJECT,
            "azp": CLIENT,
            "ver": "2.0",
            "roles": ["Sms.Send"],
        }
        claims.update(changes or {})
        return jwt.encode(claims, key or self.key, algorithm="RS256", headers={"kid": "test-key"})

    def post(self, token=None, body=None):
        headers = {} if token is None else {"Authorization": f"Bearer {token}"}
        return self.client.post("/send", json=body or {
            "phoneNumber": "+8613800138000", "otp": "001234", "correlationId": "test-id",
        }, headers=headers)

    def test_requires_valid_authorized_app_token(self):
        self.assertEqual(self.post().status_code, 401)
        for changes, expected in [
            ({"aud": "wrong"}, 401),
            ({"iss": "https://example.com/"}, 401),
            ({"exp": datetime.now(timezone.utc) - timedelta(minutes=1)}, 401),
            ({"tid": "other"}, 403),
            ({"oid": "other"}, 403),
            ({"azp": "other"}, 403),
            ({"roles": ["Other"]}, 403),
            ({"roles": "Sms.Send"}, 403),
            ({"ver": "1.0"}, 403),
        ]:
            with self.subTest(changes=changes):
                self.assertEqual(self.post(self.token(changes)).status_code, expected)
        self.assertEqual(self.post(self.token(key=self.other_key)).status_code, 401)
        self.send.assert_not_called()

    def test_signing_key_outage_fails_closed(self):
        self.verifier.keys.get_signing_key_from_jwt.side_effect = jwt.PyJWKClientConnectionError("offline")
        self.assertEqual(self.post(self.token()).status_code, 503)
        self.send.assert_not_called()

    def test_authorized_request_keeps_leading_zero_and_fails_closed_on_provider_error(self):
        response = self.post(self.token())
        self.assertEqual(response.status_code, 200)
        self.assertEqual(response.get_json(), {"status": "accepted"})
        self.send.assert_called_once_with("+8613800138000", "001234")

        self.send.return_value = False
        self.assertEqual(self.post(self.token()).status_code, 502)
        self.send.side_effect = RuntimeError("PRIVATE-OTP-001234")
        with self.assertLogs("sms_relay", level=logging.ERROR) as captured:
            self.assertEqual(self.post(self.token()).status_code, 502)
        self.assertNotIn("001234", str(captured.output))
        self.assertNotIn("PRIVATE", str(captured.output))

    def test_invalid_payload_never_sends(self):
        for body in [
            {"phoneNumber": "123", "otp": ""},
            {"phoneNumber": "123", "otp": 1234},
            {"phoneNumber": "123", "otp": "123", "correlationId": "invalid id"},
        ]:
            self.assertEqual(self.post(self.token(), body).status_code, 400)
        self.send.assert_not_called()

    def test_provider_throttling_is_propagated_without_retry(self):
        self.send.side_effect = ThrottlingException(status_code=429, message="PRIVATE")
        self.assertEqual(self.post(self.token()).status_code, 429)
        self.send.assert_called_once()


class SenderTests(unittest.TestCase):
    def test_real_sdk_clients_can_be_constructed(self):
        self.assertIsNotNone(SmsSender(settings()).client)
        self.assertIsNotNone(SmsSender(settings("verification")).client)

    def test_sms_sdk_request_contains_the_original_otp(self):
        with patch("app.SmsClient") as factory:
            client = factory.return_value
            client.send_sms_with_options.return_value = SimpleNamespace(
                status_code=200, body=SimpleNamespace(code="OK"))
            sender = SmsSender(settings())
            self.assertTrue(sender.send("+8613800138000", "001234"))
            req, runtime = client.send_sms_with_options.call_args.args
            self.assertEqual(req.phone_numbers, "8613800138000")
            self.assertEqual(json.loads(req.template_param), {"code": "001234"})
            self.assertFalse(runtime.autoretry)
            client.send_sms_with_options.return_value.body.code = "REJECTED"
            self.assertFalse(sender.send("+8613800138000", "001234"))

    def test_verification_sdk_request_preserves_current_contract(self):
        with patch("app.VerificationClient") as factory:
            client = factory.return_value
            client.send_sms_verify_code_with_options.return_value = SimpleNamespace(
                status_code=200, body=SimpleNamespace(code="OK", success=True))
            sender = SmsSender(settings("verification"))
            self.assertTrue(sender.send("+390212345678", "001234"))
            req, runtime = client.send_sms_verify_code_with_options.call_args.args
            self.assertEqual((req.country_code, req.phone_number), ("39", "0212345678"))
            self.assertEqual(json.loads(req.template_param), {"code": "001234", "min": "5"})
            self.assertEqual((req.valid_time, req.return_verify_code, req.auto_retry), (300, False, 0))
            self.assertFalse(runtime.autoretry)
            client.send_sms_verify_code_with_options.return_value.body.success = False
            self.assertFalse(sender.send("+390212345678", "001234"))

    def test_international_phone_normalization(self):
        for phone, verification, expected in [
            ("+85291234567", False, ("85291234567", None)),
            ("008613800138000", True, ("13800138000", "86")),
            ("+390212345678", True, ("0212345678", "39")),
            ("+999123456", True, ("+999123456", None)),
            ("13800138000", True, ("13800138000", None)),
        ]:
            with self.subTest(phone=phone):
                self.assertEqual(_phone_for_product(phone, verification), expected)


if __name__ == "__main__":
    unittest.main()
