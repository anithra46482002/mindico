import json
import secrets
import logging
import os
import time
import urllib.error
import urllib.request
from concurrent.futures import ThreadPoolExecutor
from app.core.config import settings

logger = logging.getLogger("email_otp")

BRAND_NAME = "Theoma"
DEFAULT_OTP_VALID_MINUTES = 5

LOGO_PATH = os.path.join(os.path.dirname(os.path.dirname(__file__)), "assets", "email_logo.png")
LOGO_URL = settings.public_base_url.rstrip("/") + "/assets/email_logo.png"

_executor = ThreadPoolExecutor(max_workers=4, thread_name_prefix="otp-email")

MAX_SEND_RETRIES = 3
RETRY_BACKOFF_SECONDS = 1.5


def generate_otp_code() -> str:
    return str(100000 + secrets.randbelow(900000))


PURPOSES = {
    "login": {
        "label": "authentication code",
        "heading": "Your authentication code",
        "intro": "Enter this code to finish signing in. Please don't share it with anyone.",
        "ignore": "If you didn't try to sign in, please reset your password as soon as possible.",
    },
    "reset": {
        "label": "password reset code",
        "heading": "Reset your password",
        "intro": "Enter this code to reset your password. Please don't share it with anyone.",
        "ignore": "If you didn't request a password reset, you can safely ignore this email. Your password won't change.",
    },
}


def _build_message(to_email: str, otp_code: str, valid_minutes: int, purpose: str = "login") -> dict:
    info = PURPOSES.get(purpose, PURPOSES["login"])
    subject = f"Your {BRAND_NAME} {info['label']}: {otp_code}"
    logo_exists = os.path.exists(LOGO_PATH)
    minutes_label = f"{valid_minutes} minute{'s' if valid_minutes != 1 else ''}"
    digits = "".join(
        f'<td style="padding:0 4px;"><div style="width:44px;height:56px;line-height:56px;text-align:center;'
        f'background-color:#ddf3e4;border:1px solid #bfe6cb;border-radius:10px;color:#0b7a33;'
        f'font-size:28px;font-weight:700;font-family:\'Segoe UI\',Arial,sans-serif;">{d}</div></td>'
        for d in otp_code
    )

    logo_html = (
        f'<img src="{LOGO_URL}" height="72" style="display:block;height:72px;width:auto;border:0;" alt="{BRAND_NAME}"/>'
        if logo_exists
        else f'<p style="margin:0;color:#12a044;font-size:20px;font-weight:700;letter-spacing:2px;text-transform:uppercase;">{BRAND_NAME}</p>'
    )

    html_body = f"""
    <html>
    <body style="margin:0;padding:0;background-color:#ffffff;font-family:'Segoe UI',Arial,sans-serif;">
        <div style="display:none;max-height:0;overflow:hidden;opacity:0;">Valid for {minutes_label}. Don\x27t share this code with anyone.</div>
        <table width="100%" cellpadding="0" cellspacing="0" style="background-color:#ffffff;padding:40px 12px;">
            <tr>
                <td align="center">
                    <table width="480" cellpadding="0" cellspacing="0" style="max-width:480px;width:100%;background-color:#f3f4f6;border:1px solid #e5e7eb;border-radius:16px;overflow:hidden;">
                        <tr>
                            <td style="background-color:#12a044;height:6px;font-size:0;line-height:0;">&nbsp;</td>
                        </tr>
                        <tr>
                            <td align="center" style="padding:32px 32px 4px 32px;">
                                {logo_html}
                            </td>
                        </tr>
                        <tr>
                            <td align="center" style="padding:20px 32px 0 32px;">
                                <h1 style="margin:0 0 8px 0;color:#111111;font-size:22px;font-weight:700;">{info["heading"]}</h1>
                                <p style="margin:0;color:#374151;font-size:14px;line-height:1.6;">{info["intro"]}</p>
                            </td>
                        </tr>
                        <tr>
                            <td align="center" style="padding:28px 32px 8px 32px;">
                                <table cellpadding="0" cellspacing="0"><tr>{digits}</tr></table>
                            </td>
                        </tr>
                        <tr>
                            <td align="center" style="padding:16px 32px 8px 32px;">
                                <p style="margin:0;color:#111111;font-size:13px;">This code is valid for <strong>{minutes_label}</strong>.</p>
                            </td>
                        </tr>
                        <tr>
                            <td style="padding:24px 32px 0 32px;">
                                <div style="border-top:1px solid #e5e7eb;"></div>
                            </td>
                        </tr>
                        <tr>
                            <td align="center" style="padding:18px 32px 30px 32px;">
                                <p style="margin:0;color:#6b7280;font-size:12px;line-height:1.6;">{info["ignore"]}</p>
                            </td>
                        </tr>
                    </table>
                    <p style="margin:18px 0 0 0;color:#9ca3af;font-size:11px;">&copy; {BRAND_NAME}</p>
                </td>
            </tr>
        </table>
    </body>
    </html>
    """

    return {
        "to": to_email,
        "name": to_email.split("@")[0],
        "subject": subject,
        "body": html_body,
    }


def _send_with_retry(to_email: str, otp_code: str, payload: dict):
    data = json.dumps(payload).encode("utf-8")
    last_error = None
    for attempt in range(1, MAX_SEND_RETRIES + 1):
        try:
            req = urllib.request.Request(
                settings.mail_api_url,
                data=data,
                method="POST",
                headers={
                    "Authorization": f"Bearer {settings.mail_api_token}",
                    "Content-Type": "application/json",
                    "Accept": "application/json",
                    "User-Agent": "mindico-backend/1.0",
                },
            )
            with urllib.request.urlopen(req, timeout=15) as resp:
                status = resp.status
                resp.read()
            logger.info(f"OTP email triggered for {to_email} (HTTP {status})")
            return
        except urllib.error.HTTPError as e:
            if 500 <= e.code < 600:
                last_error = e
                logger.warning(f"Mail API {e.code} sending to {to_email} (attempt {attempt}/{MAX_SEND_RETRIES})")
                if attempt < MAX_SEND_RETRIES:
                    time.sleep(RETRY_BACKOFF_SECONDS * attempt)
                continue
            logger.error(f"Mail API rejected OTP email to {to_email}: HTTP {e.code} {e.read()[:300]!r}")
            return
        except (urllib.error.URLError, TimeoutError, OSError) as e:
            last_error = e
            logger.warning(f"Transient error calling mail API for {to_email} (attempt {attempt}/{MAX_SEND_RETRIES}): {e}")
            if attempt < MAX_SEND_RETRIES:
                time.sleep(RETRY_BACKOFF_SECONDS * attempt)
        except Exception as e:
            logger.exception(f"Failed to send OTP email to {to_email}: {e}")
            return
    logger.error(f"Giving up sending OTP email to {to_email} after {MAX_SEND_RETRIES} attempts: {last_error}")


def send_otp_email(to_email: str, otp_code: str, valid_minutes: int = DEFAULT_OTP_VALID_MINUTES, purpose: str = "login"):
    payload = _build_message(to_email, otp_code, valid_minutes, purpose)
    _executor.submit(_send_with_retry, to_email, otp_code, payload)
