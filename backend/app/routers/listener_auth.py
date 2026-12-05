from fastapi import APIRouter, Depends, HTTPException, Header, UploadFile, File
import os
import uuid
from sqlalchemy.orm import Session
from sqlalchemy import func as sa_func
from app.core.database import get_db
from app.models.models import Listener, Session as SessionModel, Call, CallRating, ListenerBadgeTag
from datetime import datetime, timezone
import json
from app.models.models import ChatMessage
from app.core.ws_manager import manager
from app.schemas.schemas import ListenerLogin, AuthResponse, ListenerStatusUpdate, FcmTokenUpdate, ListenerProfileUpdate, ListenerChangePassword, CurrentPasswordCheck, validate_password_strength, ListenerVideoCallSettingUpdate, ListenerUpiUpdate
from app.utils.security import verify_password, generate_session_token, hash_password, session_expiry
from app.utils.audit import record_audit_event
from app.core.deps import get_current_listener

router = APIRouter(prefix="/listener", tags=["listener-auth"])

@router.get("/session/check")
def session_check(current_listener: Listener = Depends(get_current_listener)):
    return {"valid": True, "is_active": current_listener.is_active}


def _parse_list(value):
    if not value:
        return []
    try:
        return json.loads(value)
    except Exception:
        return []

@router.get("/me")
def get_me(db: Session = Depends(get_db), current_listener: Listener = Depends(get_current_listener)):
    total_seconds = db.query(sa_func.coalesce(sa_func.sum(Call.duration_seconds), 0)).filter(
        Call.callee_listener_id == current_listener.id
    ).scalar()
    total_calls = db.query(sa_func.count(Call.id)).filter(
        Call.callee_listener_id == current_listener.id,
        Call.status == "ended",
    ).scalar()
    avg_rating = db.query(sa_func.avg(CallRating.rating)).filter(CallRating.listener_id == current_listener.id).scalar()
    rating_count = db.query(sa_func.count(CallRating.id)).filter(CallRating.listener_id == current_listener.id).scalar()
    badge_tag = None
    if current_listener.badge_tag_id:
        t = db.query(ListenerBadgeTag).filter(ListenerBadgeTag.id == current_listener.badge_tag_id).first()
        if t:
            badge_tag = {"id": t.id, "name": t.name, "color": t.color}
    return {
        "id": current_listener.id,
        "name": current_listener.name,
        "phone": current_listener.phone,
        "total_talk_time_seconds": int(total_seconds),
        "total_calls": total_calls or 0,
        # The listener's own availability switch, not their socket state, so the
        # settings toggle keeps its position across restarts and reconnects.
        "is_online": bool(current_listener.is_online),
        "is_connected": manager.is_listener_online(current_listener.id),
        "admin_forced_offline": bool(current_listener.admin_forced_offline),
        "video_call_enabled": bool(current_listener.video_call_enabled),
        "video_call_disabled_by_admin": bool(current_listener.video_call_disabled_by_admin),
        "about": current_listener.about,
        "tags": _parse_list(current_listener.tags),
        "languages": _parse_list(current_listener.languages),
        "avg_rating": round(avg_rating, 1) if avg_rating else None,
        "rating_count": rating_count or 0,
        "created_at": current_listener.created_at.isoformat() if current_listener.created_at else None,
        "photo_url": current_listener.photo_url,
        "upi_id": current_listener.upi_id,
        "age": current_listener.age,
        "occupation": current_listener.occupation,
        "badge_tag": badge_tag,
    }


@router.get("/wallet")
def get_wallet(db: Session = Depends(get_db), current_listener: Listener = Depends(get_current_listener)):
    from app.models.models import ListenerCoinTransaction
    from sqlalchemy import extract, case
    from datetime import timedelta

    # created_at is stored in UTC; the day/night split is meant in IST, so
    # shift the column by the IST offset before pulling out the hour (same
    # fix as app/utils/wallet_stats.py).
    IST_OFFSET = timedelta(hours=5, minutes=30)
    since = current_listener.wallet_reset_at
    tx_since = [ListenerCoinTransaction.created_at >= since] if since is not None else []

    def is_day(col):
        ist_hour = extract('hour', col + IST_OFFSET)
        return ist_hour >= 5 and ist_hour < 21

    def split_sum(model, amount_col, time_col, filters, whole_minutes: bool = False):
        if since is not None:
            filters = [*filters, time_col >= since]
        ist_hour = extract('hour', time_col + IST_OFFSET)
        # Wallet minutes only count a call once it has run a full 60 seconds;
        # each row is floored to its own whole-minute boundary before
        # summing (see app/utils/wallet_stats.py for the same trick).
        col = (amount_col - amount_col % 60) if whole_minutes else amount_col
        day_sum = db.query(sa_func.coalesce(sa_func.sum(col), 0)).filter(
            *filters,
            ist_hour >= 5,
            ist_hour < 21,
        ).scalar()
        night_sum = db.query(sa_func.coalesce(sa_func.sum(col), 0)).filter(
            *filters,
            (ist_hour < 5) | (ist_hour >= 21),
        ).scalar()
        return int(day_sum), int(night_sum)

    def split_count(model, time_col, filters):
        if since is not None:
            filters = [*filters, time_col >= since]
        ist_hour = extract('hour', time_col + IST_OFFSET)
        day_count = db.query(sa_func.count(model.id)).filter(
            *filters,
            ist_hour >= 5,
            ist_hour < 21,
        ).scalar()
        night_count = db.query(sa_func.count(model.id)).filter(
            *filters,
            (ist_hour < 5) | (ist_hour >= 21),
        ).scalar()
        return int(day_count), int(night_count)

    audio_coins = db.query(sa_func.coalesce(sa_func.sum(ListenerCoinTransaction.amount), 0)).filter(
        ListenerCoinTransaction.listener_id == current_listener.id,
        *tx_since,
        ListenerCoinTransaction.reason == "audio_call",
    ).scalar()
    video_coins = db.query(sa_func.coalesce(sa_func.sum(ListenerCoinTransaction.amount), 0)).filter(
        ListenerCoinTransaction.listener_id == current_listener.id,
        *tx_since,
        ListenerCoinTransaction.reason == "video_call",
    ).scalar()
    chat_coins = db.query(sa_func.coalesce(sa_func.sum(ListenerCoinTransaction.amount), 0)).filter(
        ListenerCoinTransaction.listener_id == current_listener.id,
        *tx_since,
        ListenerCoinTransaction.reason == "chat_message",
    ).scalar()

    audio_seconds_day, audio_seconds_night = split_sum(
        Call, Call.duration_seconds, Call.created_at,
        [Call.callee_listener_id == current_listener.id, Call.call_type == "audio"],
        whole_minutes=True,
    )
    video_seconds_day, video_seconds_night = split_sum(
        Call, Call.duration_seconds, Call.created_at,
        [Call.callee_listener_id == current_listener.id, Call.call_type == "video"],
        whole_minutes=True,
    )
    text_msgs_day, text_msgs_night = split_count(
        ChatMessage, ChatMessage.created_at,
        [ChatMessage.listener_id == current_listener.id, ChatMessage.sender_type == "user", ChatMessage.message_type == "text"],
    )
    voice_msgs_day, voice_msgs_night = split_count(
        ChatMessage, ChatMessage.created_at,
        [ChatMessage.listener_id == current_listener.id, ChatMessage.sender_type == "user", ChatMessage.message_type == "audio"],
    )

    from app.utils.wallet_stats import current_and_previous_week
    weekly = current_and_previous_week(db, current_listener.id, since)

    from app.models.models import ListenerCreditSettings
    credit_settings = db.query(ListenerCreditSettings).first()
    coins_per_rupee = float(credit_settings.coins_per_rupee) if credit_settings and credit_settings.coins_per_rupee else 10.0

    from app.models.models import WithdrawalRequest
    last_wd = (
        db.query(WithdrawalRequest)
        .filter(WithdrawalRequest.listener_id == current_listener.id)
        .order_by(WithdrawalRequest.created_at.desc())
        .first()
    )
    latest_withdrawal = None
    if last_wd:
        latest_withdrawal = {
            "id": last_wd.id,
            "status": last_wd.status,
            "coins": last_wd.coins,
            "amount_rupees": last_wd.amount_rupees,
            "upi_id": last_wd.upi_id,
            "created_at": last_wd.created_at.isoformat() if last_wd.created_at else None,
            "decided_at": last_wd.decided_at.isoformat() if last_wd.decided_at else None,
        }

    return {
        "coins": current_listener.coins,
        "audio_call_coins": int(audio_coins),
        "audio_call_minutes": (int(audio_seconds_day) + int(audio_seconds_night)) // 60,
        "video_call_coins": int(video_coins),
        "video_call_minutes": (int(video_seconds_day) + int(video_seconds_night)) // 60,
        "chat_coins": int(chat_coins),
        "coins_per_rupee": coins_per_rupee,
        "latest_withdrawal": latest_withdrawal,
        "upi_id": current_listener.upi_id,
        "coins_value_rupees": round(current_listener.coins / coins_per_rupee, 2) if coins_per_rupee else 0,
        # All-time totals, kept for existing callers (e.g. the withdraw screen).
        "day": {
            "audio_call_minutes": audio_seconds_day // 60,
            "video_call_minutes": video_seconds_day // 60,
            "chat_messages": text_msgs_day,
            "voice_messages": voice_msgs_day,
        },
        "night": {
            "audio_call_minutes": audio_seconds_night // 60,
            "video_call_minutes": video_seconds_night // 60,
            "chat_messages": text_msgs_night,
            "voice_messages": voice_msgs_night,
        },
        # Calendar-week (Mon-Sun) breakdown shown on the wallet screen.
        "current_week": weekly["current_week"],
        "previous_week": weekly["previous_week"],
    }


@router.put("/profile")

def update_profile(payload: ListenerProfileUpdate, db: Session = Depends(get_db), current_listener: Listener = Depends(get_current_listener)):
    if payload.about is not None:
        current_listener.about = payload.about
    if payload.tags is not None:
        current_listener.tags = json.dumps(payload.tags)
    if payload.languages is not None:
        current_listener.languages = json.dumps(payload.languages)
    if payload.age is not None:
        current_listener.age = payload.age
    if payload.occupation is not None:
        current_listener.occupation = payload.occupation
    db.commit()
    return {"status": "updated"}

@router.put("/upi")
def update_upi(payload: ListenerUpiUpdate, db: Session = Depends(get_db), current_listener: Listener = Depends(get_current_listener)):
    from app.utils.upi import normalize_upi_id, verify_upi_exists
    try:
        upi = normalize_upi_id(payload.upi_id)
    except ValueError as e:
        raise HTTPException(status_code=400, detail=str(e))
    if not upi:
        raise HTTPException(status_code=400, detail="UPI ID is required")
    exists, holder_name = verify_upi_exists(upi)
    if exists is False:
        raise HTTPException(status_code=400, detail="This UPI ID does not exist. Please check and enter a valid one.")
    current_listener.upi_id = upi
    db.commit()
    return {"status": "updated", "upi_id": upi, "verified": exists is True, "holder_name": holder_name}

@router.post("/photo")
async def update_photo(file: UploadFile = File(...), db: Session = Depends(get_db), current_listener: Listener = Depends(get_current_listener)):
    ext = os.path.splitext(file.filename)[1] or ".jpg"
    filename = f"listener_{current_listener.id}_{uuid.uuid4().hex}{ext}"
    filepath = os.path.join("profile_photos", filename)
    with open(filepath, "wb") as f:
        f.write(await file.read())
    current_listener.photo_url = f"/profile_photos/{filename}"
    db.commit()
    return {"status": "updated", "photo_url": current_listener.photo_url}

@router.post("/login", response_model=AuthResponse)
async def login(payload: ListenerLogin, db: Session = Depends(get_db)):
    listener = db.query(Listener).filter(Listener.phone == payload.phone).first()
    if not listener or not verify_password(payload.password, listener.password_hash):
        raise HTTPException(status_code=401, detail="Invalid credentials")
    if not listener.is_active:
        raise HTTPException(status_code=401, detail="Invalid credentials")
    token = generate_session_token()
    db.add(SessionModel(token=token, listener_id=listener.id, expires_at=session_expiry()))
    listener.is_logged_in = True
    record_audit_event(db, "listener", listener.id, listener.name, "login")
    db.commit()
    from app.utils.listener_presence import broadcast_listener_presence
    await broadcast_listener_presence(listener)
    return AuthResponse(token=token, id=listener.id, name=listener.name)

@router.post("/status")
async def update_status(payload: ListenerStatusUpdate, db: Session = Depends(get_db), current_listener: Listener = Depends(get_current_listener)):
    from app.utils.listener_presence import broadcast_listener_presence, reject_calls_if_offline
    if current_listener.admin_forced_offline:
        raise HTTPException(status_code=403, detail="The admin has set you to offline. You cannot change your status.")
    current_listener.is_online = payload.is_online
    if not payload.is_online:
        current_listener.last_seen = datetime.now(timezone.utc)
    db.commit()
    await reject_calls_if_offline(db, current_listener)
    await broadcast_listener_presence(current_listener)
    return {"status": "updated", "is_online": current_listener.is_online, "admin_forced_offline": False}


@router.post("/video-call-setting")
async def update_video_call_setting(payload: ListenerVideoCallSettingUpdate, db: Session = Depends(get_db), current_listener: Listener = Depends(get_current_listener)):
    """Let the listener turn their own video-calling feature on/off."""
    current_listener.video_call_enabled = payload.enabled
    db.commit()
    await manager.broadcast_to_all_users({
        "type": "listener_video_call_changed",
        "listener_id": current_listener.id,
        "video_call_enabled": bool(current_listener.video_call_enabled) and not bool(current_listener.video_call_disabled_by_admin),
    })
    return {
        "status": "updated",
        "video_call_enabled": current_listener.video_call_enabled,
    }


@router.post("/logout")
async def logout(authorization: str = Header(...), db: Session = Depends(get_db), current_listener: Listener = Depends(get_current_listener)):
    token = authorization.replace("Bearer ", "")
    db.query(SessionModel).filter(SessionModel.token == token).delete()
    db.flush()
    current_listener.is_logged_in = False
    current_listener.last_seen = datetime.now(timezone.utc)
    # Otherwise a call placed after logout still reaches this device: the
    # push only checks for a stored token, not whether anyone is logged in.
    current_listener.fcm_token = None
    record_audit_event(db, "listener", current_listener.id, current_listener.name, "logout")
    db.commit()
    from app.utils.listener_presence import broadcast_listener_presence, reject_calls_if_offline
    await manager.disconnect_listener(current_listener.id)
    await reject_calls_if_offline(db, current_listener)
    await broadcast_listener_presence(current_listener)
    return {"status": "logged_out"}

@router.post("/verify-password")
def verify_current_password(payload: CurrentPasswordCheck, current_listener: Listener = Depends(get_current_listener)):
    """Checks only whether the current password is correct. Used by the app
    to surface that error before evaluating confirm-password / rules."""
    if not verify_password(payload.current_password, current_listener.password_hash):
        raise HTTPException(status_code=400, detail="Current password is incorrect")
    return {"status": "ok"}


@router.post("/change-password")
def change_password(payload: ListenerChangePassword, db: Session = Depends(get_db), current_listener: Listener = Depends(get_current_listener)):
    if not verify_password(payload.current_password, current_listener.password_hash):
        raise HTTPException(status_code=400, detail="Current password is incorrect")
    if verify_password(payload.new_password, current_listener.password_hash):
        raise HTTPException(status_code=400, detail="New password must be different from your current password")
    try:
        validate_password_strength(payload.new_password)
    except ValueError as e:
        raise HTTPException(status_code=400, detail=str(e))
    current_listener.password_hash = hash_password(payload.new_password)
    db.commit()
    return {"status": "password_changed"}


@router.post("/fcm-token")
def update_fcm_token(payload: FcmTokenUpdate, db: Session = Depends(get_db), current_listener: Listener = Depends(get_current_listener)):
    current_listener.fcm_token = payload.fcm_token
    db.commit()
    return {"status": "updated"}

@router.get("/users")
def get_users(db: Session = Depends(get_db), current_listener: Listener = Depends(get_current_listener)):
    from app.models.models import User
    from app.models.models import ListenerFollow
    users = db.query(User).filter(User.is_active == True).all()
    messaged_ids = {
        row[0]
        for row in db.query(ChatMessage.user_id)
        .filter(ChatMessage.listener_id == current_listener.id)
        .distinct()
        .all()
    }
    follower_ids = {
        row[0]
        for row in db.query(ListenerFollow.user_id)
        .filter(ListenerFollow.listener_id == current_listener.id)
        .all()
    }
    return [
        {
            "has_messaged": u.id in messaged_ids,
            "is_follower": u.id in follower_ids,
            "id": u.id,
            "name": u.name,
            "username": u.username,
            "is_online": manager.is_user_online(u.id),
            "bio": u.bio,
            "photo_url": u.photo_url,
        }
        for u in users
    ]


@router.get("/user/{user_id}")
def get_user_profile(
    user_id: int,
    db: Session = Depends(get_db),
    current_listener: Listener = Depends(get_current_listener),
):
    """The public profile a listener sees when they tap a user.

    Deliberately limited to what the listener needs to recognise who they are
    talking to: the contact details, coin balance and settings on the account
    are never exposed here.
    """
    from app.models.models import User

    user = db.query(User).filter(User.id == user_id, User.is_active == True).first()
    if not user:
        raise HTTPException(status_code=404, detail="User not found")
    return {
        "id": user.id,
        "name": user.name,
        "username": user.username,
        "bio": user.bio,
        "photo_url": user.photo_url,
        "is_online": manager.is_user_online(user.id),
        "last_seen": user.last_seen.isoformat() if user.last_seen else None,
        "created_at": user.created_at.isoformat() if user.created_at else None,
    }