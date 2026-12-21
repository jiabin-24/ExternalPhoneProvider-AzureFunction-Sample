import json
import logging
import os
import re
from dataclasses import dataclass, field
from typing import Callable
from uuid import UUID

import jwt
import phonenumbers
from alibabacloud_dypnsapi20170525 import models as verification_models
from alibabacloud_dypnsapi20170525.client import Client as VerificationClient
from alibabacloud_dysmsapi20170525 import models as sms_models
from alibabacloud_dysmsapi20170525.client import Client as SmsClient
from alibabacloud_tea_openapi.exceptions import ThrottlingException
from alibabacloud_tea_openapi.models import Config
from alibabacloud_tea_util.models import RuntimeOptions
from darabonba.exceptions import DaraException
from flask import Flask, jsonify, request

LOG = logging.getLogger("sms_relay")
CORRELATION_PATTERN = re.compile(r"[A-Za-z0-9][A-Za-z0-9._:-]{0,127}\Z")


def _required(name: str) -> str:
    value = os.environ.get(name, "").strip()
    if not value:
        raise ValueError(f"{name} must be configured")
    return value


def _guid(name: str) -> str:
    try:
        return str(UUID(_required(name)))
    except ValueError as error:
        raise ValueError(f"{name} must be a GUID") from error


@dataclass(frozen=True)
class Settings:
    tenant_id: str
    audience: str
    caller_client_id: str
    caller_object_id: str
    product: str
    sign_name: str
    template_code: str
    access_key_id: str = field(repr=False)
    access_key_secret: str = field(repr=False)
    security_token: str | None = field(repr=False)

    @classmethod
    def from_env(cls) -> "Settings":
        product = _required("ALIYUN_SMS_PRODUCT")
        if product not in ("sms", "verification"):
            raise ValueError("ALIYUN_SMS_PRODUCT must be sms or verification")
        return cls(
            tenant_id=_guid("ENTRA_TENANT_ID"),
            audience=_guid("ENTRA_API_CLIENT_ID"),
            caller_client_id=_guid("ENTRA_CALLER_CLIENT_ID"),
            caller_object_id=_guid("ENTRA_CALLER_OBJECT_ID"),
            product=product,
            sign_name=_required("ALIYUN_SMS_SIGN_NAME"),
            template_code=_required("ALIYUN_SMS_TEMPLATE_CODE"),
            access_key_id=_required("ALIBABA_CLOUD_ACCESS_KEY_ID"),
            access_key_secret=_required("ALIBABA_CLOUD_ACCESS_KEY_SECRET"),
            security_token=os.environ.get("ALIBABA_CLOUD_SECURITY_TOKEN") or None,
        )


class TokenVerifier:
    def __init__(self, settings: Settings):
        self.settings = settings
        self.issuer = f"https://login.microsoftonline.com/{settings.tenant_id}/v2.0"
        self.keys = jwt.PyJWKClient(
            f"https://login.microsoftonline.com/{settings.tenant_id}/discovery/v2.0/keys",
            timeout=2,
            lifespan=3600,
        )

    def verify(self, token: str) -> bool:
        key = self.keys.get_signing_key_from_jwt(token)
        claims = jwt.decode(
            token,
            key.key,
            algorithms=["RS256"],
            audience=self.settings.audience,
            issuer=self.issuer,
            options={"require": ["exp", "iss", "aud", "tid", "oid", "azp", "ver", "roles"]},
        )
        roles = claims.get("roles")
        return (
            claims["ver"] == "2.0"
            and claims["tid"] == self.settings.tenant_id
            and claims["oid"] == self.settings.caller_object_id
            and claims["azp"] == self.settings.caller_client_id
            and isinstance(roles, list)
            and "Sms.Send" in roles
        )


def _phone_for_product(phone: str, verification: bool) -> tuple[str, str | None]:
    phone = phone.strip()
    prefix_length = 1 if phone.startswith("+") else 2 if phone.startswith("00") else 0
    if not prefix_length:
        return phone, None
    number = phone[prefix_length:]
    if not verification:
        return number, None
    for length in range(1, min(4, len(number))):
        country = number[:length]
        if country.isascii() and country.isdigit() and int(country) in phonenumbers.COUNTRY_CODE_TO_REGION_CODE:
            return number[length:], country
    return phone, None


class SmsSender:
    def __init__(self, settings: Settings):
        self.settings = settings
        verification = settings.product == "verification"
        config = Config(
            access_key_id=settings.access_key_id,
            access_key_secret=settings.access_key_secret,
            security_token=settings.security_token,
            protocol="HTTPS",
            endpoint="dypnsapi.aliyuncs.com" if verification else "dysmsapi.aliyuncs.com",
        )
        self.client = VerificationClient(config) if verification else SmsClient(config)
        self.runtime = RuntimeOptions(autoretry=False, connect_timeout=1500, read_timeout=1500)

    def send(self, phone: str, otp: str) -> bool:
        verification = self.settings.product == "verification"
        phone, country_code = _phone_for_product(phone, verification)
        template = {"code": otp}
        if verification:
            template["min"] = "5"
            response = self.client.send_sms_verify_code_with_options(
                verification_models.SendSmsVerifyCodeRequest(
                    phone_number=phone,
                    country_code=country_code,
                    sign_name=self.settings.sign_name,
                    template_code=self.settings.template_code,
                    template_param=json.dumps(template, separators=(",", ":")),
                    valid_time=300,
                    return_verify_code=False,
                    auto_retry=0,
                ),
                self.runtime,
            )
            return (
                response.status_code is not None
                and 200 <= response.status_code < 300
                and response.body is not None
                and response.body.code == "OK"
                and response.body.success is True
            )
        response = self.client.send_sms_with_options(
            sms_models.SendSmsRequest(
                phone_numbers=phone,
                sign_name=self.settings.sign_name,
                template_code=self.settings.template_code,
                template_param=json.dumps(template, separators=(",", ":")),
            ),
            self.runtime,
        )
        return (
            response.status_code is not None
            and 200 <= response.status_code < 300
            and response.body is not None
            and response.body.code == "OK"
        )


def create_app(
    settings: Settings | None = None,
    verify: Callable[[str], bool] | None = None,
    send: Callable[[str, str], bool] | None = None,
) -> Flask:
    settings = settings or Settings.from_env()
    verify = verify or TokenVerifier(settings).verify
    send = send or SmsSender(settings).send
    app = Flask(__name__)
    app.config["MAX_CONTENT_LENGTH"] = 16384

    @app.post("/send")
    def send_sms():
        authorization = request.headers.get("Authorization", "")
        scheme, separator, token = authorization.partition(" ")
        if not separator or scheme.lower() != "bearer" or not token or len(token) > 16384:
            return jsonify(error="unauthorized"), 401
        try:
            authorized = verify(token)
        except jwt.PyJWKClientConnectionError:
            LOG.error("Token signing keys unavailable")
            return jsonify(error="authentication_unavailable"), 503
        except (jwt.InvalidTokenError, jwt.PyJWKClientError):
            return jsonify(error="unauthorized"), 401
        except Exception:
            LOG.error("Token verification failed")
            return jsonify(error="authentication_unavailable"), 503
        if not authorized:
            return jsonify(error="forbidden"), 403

        payload = request.get_json(silent=True)
        if not isinstance(payload, dict):
            return jsonify(error="invalid_request"), 400
        phone, otp, correlation = (
            payload.get("phoneNumber"), payload.get("otp"), payload.get("correlationId")
        )
        if (
            not isinstance(phone, str) or not phone.strip() or len(phone) > 32
            or not isinstance(otp, str) or not otp.strip() or len(otp) > 64
            or (correlation is not None and (
                not isinstance(correlation, str) or not CORRELATION_PATTERN.fullmatch(correlation)))
        ):
            return jsonify(error="invalid_request"), 400
        try:
            accepted = send(phone, otp)
        except (ThrottlingException, DaraException) as error:
            status = getattr(error, "status_code", None) or getattr(error, "statusCode", None)
            if status == 429:
                LOG.warning("SMS provider throttled request; correlation_id=%s", correlation)
                return jsonify(error="provider_throttled"), 429
            LOG.error("SMS provider request failed; correlation_id=%s", correlation)
            return jsonify(error="provider_unavailable"), 502
        except Exception:
            LOG.error("SMS provider request failed; correlation_id=%s", correlation)
            return jsonify(error="provider_unavailable"), 502
        if not accepted:
            LOG.warning("SMS provider rejected request; correlation_id=%s", correlation)
            return jsonify(error="provider_rejected"), 502
        LOG.info("SMS provider accepted request; correlation_id=%s", correlation)
        return jsonify(status="accepted"), 200

    return app
