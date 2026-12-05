import re
from urllib.parse import quote

_UPI_RE = re.compile(r"^[A-Za-z0-9.\-_]{2,256}@[A-Za-z][A-Za-z0-9.\-]{1,63}$")


def normalize_upi_id(value: str | None) -> str | None:
    if value is None:
        return None
    cleaned = value.strip().lower()
    if not cleaned:
        return None
    if not _UPI_RE.match(cleaned):
        raise ValueError("Enter a valid UPI ID, for example name@bank")
    return cleaned


def build_upi_link(upi_id: str, payee_name: str, amount_rupees: float) -> str:
    pa = quote(upi_id, safe="@")
    pn = quote(payee_name or "Listener", safe="")
    return f"upi://pay?pa={pa}&pn={pn}&am={amount_rupees:.2f}&cu=INR"

def verify_upi_exists(upi_id: str) -> tuple[bool | None, str | None]:
    import httpx
    from app.core.config import settings

    if not settings.razorpay_key_id or not settings.razorpay_key_secret:
        return None, None
    try:
        resp = httpx.post(
            "https://api.razorpay.com/v1/payments/validate/vpa",
            json={"vpa": upi_id},
            auth=(settings.razorpay_key_id, settings.razorpay_key_secret),
            timeout=8,
        )
    except httpx.HTTPError:
        return None, None
    if resp.status_code == 200:
        data = resp.json()
        if data.get("success"):
            return True, data.get("customer_name")
        return False, None
    if resp.status_code == 400:
        try:
            desc = (resp.json().get("error") or {}).get("description", "").lower()
        except ValueError:
            desc = ""
        if "invalid vpa" in desc or "vpa" in desc and "invalid" in desc:
            return False, None
    return None, None
