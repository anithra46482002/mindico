from fastapi import APIRouter, Depends, HTTPException
from sqlalchemy.orm import Session
from app.core.database import get_db
from app.models.models import User, CoinSettings, Listener, ListenerCoinRate
from app.routers.admin import verify_admin
from app.utils.coins import get_coin_settings, invalidate_coin_settings_cache
from app.core.ws_manager import manager
from pydantic import BaseModel

router = APIRouter(prefix="/admin/coins", tags=["admin_coins"])

class CoinAdjust(BaseModel):
    user_id: int
    amount: int

class ListenerCoinAdjust(BaseModel):
    listener_id: int
    amount: int

class CoinSettingsUpdate(BaseModel):
    audio_coins_per_minute: int
    video_coins_per_minute: int
    chat_message_coins: int
    voice_message_coins: int


@router.get("/users")
def list_users(db: Session = Depends(get_db), _=Depends(verify_admin)):
    users = db.query(User).all()
    # `username`/`email` are shown in the admin panel's user list and detail
    # header, and are searchable there, so they travel with every row.
    result = [{"id": u.id, "name": u.name, "username": u.username, "email": u.email, "phone": u.phone, "coins": u.coins, "is_active": u.is_active, "is_online": manager.is_user_online(u.id), "bio": u.bio, "photo_url": u.photo_url, "video_call_disabled_by_admin": u.video_call_disabled_by_admin} for u in users]
    result.sort(key=lambda x: not x["is_online"])
    return result

@router.post("/adjust")
def adjust_coins(payload: CoinAdjust, db: Session = Depends(get_db), _=Depends(verify_admin)):
    user = db.query(User).filter(User.id == payload.user_id).first()
    if not user:
        raise HTTPException(status_code=404, detail="User not found")
    user.coins += payload.amount
    if user.coins < 0:
        user.coins = 0
    db.commit()
    return {"id": user.id, "coins": user.coins}

@router.get("/listeners")
def list_listeners(db: Session = Depends(get_db), _=Depends(verify_admin)):
    listeners = db.query(Listener).all()
    result = [{"id": l.id, "name": l.name, "phone": l.phone, "coins": l.coins, "is_active": l.is_active, "is_online": manager.is_listener_online(l.id), "visible_to_users": l.effective_online, "is_logged_in": bool(l.is_logged_in), "status_on": bool(l.is_online) and not bool(l.admin_forced_offline), "admin_forced_offline": bool(l.admin_forced_offline), "about": l.about, "tags": l.tags, "languages": l.languages, "photo_url": l.photo_url, "age": l.age, "occupation": l.occupation, "video_call_disabled_by_admin": bool(l.video_call_disabled_by_admin)} for l in listeners]
    result.sort(key=lambda x: not x["is_online"])
    return result

@router.post("/listener/adjust")
def adjust_listener_coins(payload: ListenerCoinAdjust, db: Session = Depends(get_db), _=Depends(verify_admin)):
    listener = db.query(Listener).filter(Listener.id == payload.listener_id).first()
    if not listener:
        raise HTTPException(status_code=404, detail="Listener not found")
    listener.coins += payload.amount
    if listener.coins < 0:
        listener.coins = 0
    db.commit()
    return {"id": listener.id, "coins": listener.coins}

@router.get("/settings")
def get_settings(db: Session = Depends(get_db), _=Depends(verify_admin)):
    s = get_coin_settings(db)
    return {"audio_coins_per_minute": s.audio_coins_per_minute, "video_coins_per_minute": s.video_coins_per_minute, "chat_message_coins": s.chat_message_coins, "voice_message_coins": s.voice_message_coins}

@router.post("/settings")
def update_settings(payload: CoinSettingsUpdate, db: Session = Depends(get_db), _=Depends(verify_admin)):
    # Fetch the tracked row directly rather than through get_coin_settings(),
    # which may hand back a detached cached copy that db.commit() wouldn't
    # persist.
    s = db.query(CoinSettings).first()
    if not s:
        s = CoinSettings()
        db.add(s)
    s.audio_coins_per_minute = payload.audio_coins_per_minute
    s.video_coins_per_minute = payload.video_coins_per_minute
    s.chat_message_coins = payload.chat_message_coins
    s.voice_message_coins = payload.voice_message_coins
    db.commit()
    invalidate_coin_settings_cache()
    return {"audio_coins_per_minute": s.audio_coins_per_minute, "video_coins_per_minute": s.video_coins_per_minute, "chat_message_coins": s.chat_message_coins, "voice_message_coins": s.voice_message_coins}


class ListenerRateUpdate(BaseModel):
    listener_id: int
    audio_coins_per_minute: int
    video_coins_per_minute: int
    chat_message_coins: int
    voice_message_coins: int

def _rate_out(r: ListenerCoinRate) -> dict:
    return {"listener_id": r.listener_id, "audio_coins_per_minute": r.audio_coins_per_minute, "video_coins_per_minute": r.video_coins_per_minute, "chat_message_coins": r.chat_message_coins, "voice_message_coins": r.voice_message_coins}

@router.get("/listener-rates")
def list_listener_rates(db: Session = Depends(get_db), _=Depends(verify_admin)):
    return [_rate_out(r) for r in db.query(ListenerCoinRate).all()]

@router.post("/listener-rates")
def set_listener_rate(payload: ListenerRateUpdate, db: Session = Depends(get_db), _=Depends(verify_admin)):
    if min(payload.audio_coins_per_minute, payload.video_coins_per_minute, payload.chat_message_coins, payload.voice_message_coins) < 0:
        raise HTTPException(status_code=400, detail="Coin values cannot be negative")
    listener = db.query(Listener).filter(Listener.id == payload.listener_id).first()
    if not listener:
        raise HTTPException(status_code=404, detail="Listener not found")
    r = db.query(ListenerCoinRate).filter(ListenerCoinRate.listener_id == payload.listener_id).first()
    if not r:
        r = ListenerCoinRate(listener_id=payload.listener_id)
        db.add(r)
    r.audio_coins_per_minute = payload.audio_coins_per_minute
    r.video_coins_per_minute = payload.video_coins_per_minute
    r.chat_message_coins = payload.chat_message_coins
    r.voice_message_coins = payload.voice_message_coins
    db.commit()
    return _rate_out(r)

@router.delete("/listener-rates/{listener_id}")
def delete_listener_rate(listener_id: int, db: Session = Depends(get_db), _=Depends(verify_admin)):
    db.query(ListenerCoinRate).filter(ListenerCoinRate.listener_id == listener_id).delete()
    db.commit()
    return {"listener_id": listener_id, "deleted": True}


class ListenerCreditSettingsUpdate(BaseModel):
    coins_per_rupee: float
    audio_coins_per_minute: int
    video_coins_per_minute: int
    chat_message_coins: int
    voice_message_coins: int

def _credit_out(s) -> dict:
    return {"coins_per_rupee": s.coins_per_rupee, "audio_coins_per_minute": s.audio_coins_per_minute, "video_coins_per_minute": s.video_coins_per_minute, "chat_message_coins": s.chat_message_coins, "voice_message_coins": s.voice_message_coins}

@router.get("/listener-credit-settings")
def get_listener_credit_settings(db: Session = Depends(get_db), _=Depends(verify_admin)):
    from app.models.models import ListenerCreditSettings
    s = db.query(ListenerCreditSettings).first()
    if not s:
        s = ListenerCreditSettings(coins_per_rupee=10, audio_coins_per_minute=0, video_coins_per_minute=0, chat_message_coins=0, voice_message_coins=0)
        db.add(s)
        db.commit()
        db.refresh(s)
    return _credit_out(s)

def _fmt_num(n) -> str:
    n = float(n)
    return str(int(n)) if n == int(n) else f"{n:g}"

def _fmt_rupees(coins, per_rupee) -> str:
    return f"₹{coins / per_rupee:.2f}" if per_rupee else "₹0.00"

@router.post("/listener-credit-settings")
def update_listener_credit_settings(payload: ListenerCreditSettingsUpdate, db: Session = Depends(get_db), admin=Depends(verify_admin)):
    from app.models.models import ListenerCreditSettings, ListenerCreditAuditLog
    if payload.coins_per_rupee <= 0:
        raise HTTPException(status_code=400, detail="Coins per rupee must be greater than 0")
    if min(payload.audio_coins_per_minute, payload.video_coins_per_minute, payload.chat_message_coins, payload.voice_message_coins) < 0:
        raise HTTPException(status_code=400, detail="Coin values cannot be negative")
    s = db.query(ListenerCreditSettings).first()
    if not s:
        s = ListenerCreditSettings(coins_per_rupee=10, audio_coins_per_minute=0, video_coins_per_minute=0, chat_message_coins=0, voice_message_coins=0)
        db.add(s)
        db.flush()
    old_rate = float(s.coins_per_rupee)
    new_rate = float(payload.coins_per_rupee)
    changes = []
    if old_rate != new_rate:
        changes.append(f"Coin rate: ₹1 = {_fmt_num(old_rate)} coins → ₹1 = {_fmt_num(new_rate)} coins")
    fields = [
        ("audio_coins_per_minute", "Audio call credit / minute"),
        ("video_coins_per_minute", "Video call credit / minute"),
        ("chat_message_coins", "Chat message credit / message"),
        ("voice_message_coins", "Voice message credit / message"),
    ]
    for attr, label in fields:
        old_v = getattr(s, attr)
        new_v = getattr(payload, attr)
        if old_v != new_v or (old_rate != new_rate and (old_v or new_v)):
            changes.append(f"{label}: {old_v} coins ({_fmt_rupees(old_v, old_rate)}) → {new_v} coins ({_fmt_rupees(new_v, new_rate)})")
    s.coins_per_rupee = payload.coins_per_rupee
    s.audio_coins_per_minute = payload.audio_coins_per_minute
    s.video_coins_per_minute = payload.video_coins_per_minute
    s.chat_message_coins = payload.chat_message_coins
    s.voice_message_coins = payload.voice_message_coins
    if changes:
        db.add(ListenerCreditAuditLog(admin_id=admin.id, admin_username=admin.username, details="\n".join(changes)))
    db.commit()
    db.refresh(s)
    return _credit_out(s)

@router.get("/listener-credit-settings/audit-log")
def listener_credit_audit_log(db: Session = Depends(get_db), _=Depends(verify_admin)):
    from app.models.models import ListenerCreditAuditLog
    rows = db.query(ListenerCreditAuditLog).order_by(ListenerCreditAuditLog.created_at.desc()).limit(200).all()
    return [{"id": r.id, "admin_username": r.admin_username, "details": r.details, "created_at": r.created_at.isoformat() if r.created_at else None} for r in rows]
