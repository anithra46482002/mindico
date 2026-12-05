#calls.py
import asyncio
import uuid
from datetime import datetime, timezone, timedelta
# pyrefly: ignore [missing-import]
from fastapi import APIRouter, Depends, HTTPException
# pyrefly: ignore [missing-import]
from app.schemas.schemas import CallHistoryOut
from sqlalchemy.orm import Session
from app.models.models import CallRating
from app.core.config import settings
from fastapi import Request
from app.core.database import get_db, SessionLocal
from app.core.deps import get_current_user, get_current_listener, get_current_participant
from app.models.models import Listener, Call, User, ListenerBadgeTag
from app.schemas.schemas import CallInitiate
from app.utils.livekit_token import generate_token
from app.utils.fcm import send_call_notification, send_call_cancelled, send_call_rejected, send_call_accepted, send_call_ended, send_call_coin_exceeded, send_call_missed, send_async, is_invalid_token_error
from app.models.models import CallRecording
from app.utils.livekit_egress import start_recording, stop_recording, enqueue_egress_start
from app.utils.recording_toggle import is_recording_enabled
from app.utils.livekit_room import delete_room_background


from app.utils.coins import remaining_call_seconds, reconcile_call_billing, bill_call_minute, coins_per_minute
from app.routers.weekly_challenge import add_talktime_seconds
from app.schemas.schemas import CallInitiate
from app.core.ws_manager import manager
from app.schemas.schemas import CallRatingSubmit, CallSummaryOut, ListenerReviewOut
from livekit import api as livekit_api

RINGING_TIMEOUT = timedelta(seconds=60)
BILLING_ACTIVE_STATUSES = ("accepted",)

router = APIRouter(prefix="/call", tags=["call"])


def _push_in_background(fn, entity, *args, **kwargs) -> None:
    token = entity.fcm_token
    if not token:
        return
    entity_cls, entity_id = type(entity), entity.id

    def on_error(error: Exception) -> None:
        if not is_invalid_token_error(error):
            return
        db = SessionLocal()
        try:
            db.query(entity_cls).filter(entity_cls.id == entity_id, entity_cls.fcm_token == token).update(
                {entity_cls.fcm_token: None}, synchronize_session=False
            )
            db.commit()
        finally:
            db.close()

    send_async(fn, token, *args, on_error=on_error, **kwargs)


async def _finalize_call_billing(db: Session, call: Call, duration_seconds: int) -> None:
    call.duration_seconds = duration_seconds
    user = db.query(User).filter(User.id == call.caller_user_id).first()
    if user:
        await reconcile_call_billing(db, call, duration_seconds)
    if call.callee_listener_id:
        add_talktime_seconds(db, call.callee_listener_id, duration_seconds)
    db.commit()


def _elapsed_since_connected(call: Call) -> int:
    """Seconds since the call clock started, computed server side so both apps
    agree regardless of their own clocks."""
    if not call.connected_at:
        return 0
    connected_at = call.connected_at
    if connected_at.tzinfo is None:
        connected_at = connected_at.replace(tzinfo=timezone.utc)
    return max(0, int((datetime.now(timezone.utc) - connected_at).total_seconds()))


def _compute_call_duration(call: Call, override_seconds: int | None = None) -> int:
    if override_seconds is not None:
        return int(override_seconds)
    if call.connected_at:
        connected_at = call.connected_at
        if connected_at.tzinfo is None:
            connected_at = connected_at.replace(tzinfo=timezone.utc)
        return int((datetime.now(timezone.utc) - connected_at).total_seconds())
    return 0

async def run_call_billing(call_id: int):
    """Background task: bills one minute immediately, then every 60s while
    the call is active. Ends the call if the user runs out of coins."""
    first_tick = True
    while True:
        if not first_tick:
            await asyncio.sleep(60)
        first_tick = False
        db = SessionLocal()
        try:
            call = db.query(Call).filter(Call.id == call_id).first()
            if not call or call.status not in BILLING_ACTIVE_STATUSES:
                return
            result = await bill_call_minute(db, call)
            if result is None:
                await _end_call_insufficient_coins(db, call_id)
                return
        except Exception as e:
            db.rollback()
            print(f"[BILLING ERROR] call {call_id}: {e!r}")
        finally:
            db.close()

async def _end_call_insufficient_coins(db: Session, call_id: int):
    call = db.query(Call).filter(Call.id == call_id).first()
    if not call:
        return
    listener = db.query(Listener).filter(Listener.id == call.callee_listener_id).first()
    # Delegate to finalize_abandoned_call so this path gets the exact same
    # billing reconciliation, weekly-challenge talktime credit, and egress
    # stop as every other way a call can end. Skip its generic "call ended"
    # push so we can send the more specific "coin exceeded" one below instead.
    claimed = await finalize_abandoned_call(db, call, notify_user=False, notify_listener=False)
    if not claimed:
        return
    user = db.query(User).filter(User.id == call.caller_user_id).first()
    if user:
        _push_in_background(send_call_coin_exceeded, user, call_id)
    if listener:
        _push_in_background(send_call_coin_exceeded, listener, call_id)



@router.post("/initiate")
def initiate_call(payload: CallInitiate, db: Session = Depends(get_db), current_user: User = Depends(get_current_user)):
    listener = db.query(Listener).filter(Listener.id == payload.listener_id).first()
    if not listener or not listener.is_active:
        raise HTTPException(status_code=404, detail="Listener not found")
    if current_user.gender_preference in ("male", "female") and listener.gender != current_user.gender_preference:
        raise HTTPException(status_code=404, detail="Listener not found")
    if not listener.effective_online:
        raise HTTPException(status_code=409, detail="Listener is unavailable right now")
    call_type = payload.call_type if payload.call_type in ("audio", "video") else "audio"
    if call_type == "video" and current_user.video_call_disabled_by_admin:
        raise HTTPException(status_code=403, detail="Admin has disabled video calls for your account")
    if call_type == "video" and not current_user.video_call_enabled:
        raise HTTPException(status_code=403, detail="Video calls are disabled in your settings")
    if call_type == "video" and listener.video_call_disabled_by_admin:
        raise HTTPException(status_code=403, detail="Video calls are disabled for this listener")
    if call_type == "video" and not listener.video_call_enabled:
        raise HTTPException(status_code=403, detail="This listener has video calls disabled")
    per_minute = coins_per_minute(db, call_type, listener.id)
    if current_user.coins < per_minute:
        raise HTTPException(status_code=402, detail="Not enough coins to start this call")
    db.query(Call).filter(
        Call.caller_user_id == current_user.id,
        Call.status == "ringing",
    ).update({"status": "cancelled"}, synchronize_session=False)
    db.commit()
    room_name = f"call-{uuid.uuid4().hex[:12]}"
    call = Call(room_name=room_name, caller_user_id=current_user.id, callee_listener_id=listener.id, status="ringing", call_type=call_type)
    db.add(call)
    try:
        db.commit()
    except Exception:
        db.rollback()
        raise HTTPException(status_code=409, detail="Listener is busy")
    db.refresh(call)
    # No token returned yet — user joins LiveKit only after listener accepts.
    # The push goes out on a worker thread so the caller gets `call_id` back and
    # can start ringing without waiting on the FCM round trip.
    if listener.fcm_token:
        send_async(
            send_call_notification,
            listener.fcm_token, room_name, current_user.name, current_user.id, call.id,
            call_type=call_type, caller_photo_url=current_user.photo_url or "",
        )
    return {"call_id": call.id}

async def _notify_caller_accepted(db: Session, call: Call) -> None:
    """Hand the caller their LiveKit token the moment the listener accepts, so
    both sides negotiate with LiveKit at the same time instead of the caller
    waiting for the listener to finish joining first.

    The websocket is the fast path (the caller is sitting on the call screen
    with it open); the push is the fallback for a socket that just dropped."""
    user = db.query(User).filter(User.id == call.caller_user_id).first()
    if not user:
        return
    user_token = generate_token(call.room_name, f"user-{user.id}", user.name)
    await manager.send_to_user(user.id, {
        "type": "call_accepted",
        "call_id": call.id,
        "room_name": call.room_name,
        "token": user_token,
        "livekit_url": settings.livekit_url,
        "call_type": call.call_type,
    })
    if user.fcm_token:
        send_async(send_call_accepted, user.fcm_token, call.id, call.room_name, user_token, settings.livekit_url)


@router.post("/{call_id}/accept")
async def accept_call(call_id: int, db: Session = Depends(get_db), current_listener: Listener = Depends(get_current_listener)):
    call = db.query(Call).filter(Call.id == call_id, Call.callee_listener_id == current_listener.id).first()
    if not call:
        raise HTTPException(status_code=404, detail="Call not found")
    if call.status == "accepted":
        listener_token = generate_token(call.room_name, f"listener-{current_listener.id}", current_listener.name)
        await _notify_caller_accepted(db, call)
        return {"room_name": call.room_name, "token": listener_token, "livekit_url": settings.livekit_url, "call_type": call.call_type}
    if call.status != "ringing":
        raise HTTPException(status_code=400, detail="Call has already been cancelled, ended, or accepted")
    if not current_listener.effective_online:
        await reject_ringing_calls_for_listener(db, current_listener.id)
        raise HTTPException(status_code=409, detail="You are offline, so you cannot accept calls")
    if datetime.now(timezone.utc) - call.created_at.replace(tzinfo=timezone.utc) > RINGING_TIMEOUT:
        call.status = "missed"
        db.commit()
        from app.routers.chat import record_call_message
        await record_call_message(
            db,
            user_id=call.caller_user_id,
            listener_id=call.callee_listener_id,
            call_id=call.id,
            call_type=call.call_type,
            call_status="missed",
        )
        raise HTTPException(status_code=408, detail="Call timed out")
    call.status = "accepted"
    db.commit()
    # Tell every user's home screen this listener is now busy, so other users
    # see "In call" instead of "Online" while this call is ongoing.
    await manager.broadcast_to_all_users({
        "type": "listener_call_status",
        "listener_id": current_listener.id,
        "is_in_call": True,
    })
    listener_token = generate_token(call.room_name, f"listener-{current_listener.id}", current_listener.name)
    await _notify_caller_accepted(db, call)
    return {"room_name": call.room_name, "token": listener_token, "livekit_url": settings.livekit_url, "call_type": call.call_type}

@router.post("/{call_id}/ready")
async def ready_call(call_id: int, db: Session = Depends(get_db), current_listener: Listener = Depends(get_current_listener)):
    call = db.query(Call).filter(Call.id == call_id, Call.callee_listener_id == current_listener.id).first()
    if not call:
        raise HTTPException(status_code=404, detail="Call not found")
    if call.status != "accepted":
        raise HTTPException(status_code=400, detail="Call is not in accepted state")
    if call.connected_at is None:
        call.connected_at = datetime.now(timezone.utc)
        db.commit()
        asyncio.create_task(run_call_billing(call.id))
    user = db.query(User).filter(User.id == call.caller_user_id).first()
    max_seconds = remaining_call_seconds(db, user, call, _elapsed_since_connected(call)) if user else 0
    # The caller was already handed their token at accept time; repeat it here so
    # a socket that reconnected in between still gets it. The client ignores the
    # duplicate.
    await _notify_caller_accepted(db, call)
    # Both call screens seed their timer from this, so they tick together and
    # match the billed duration instead of each starting whenever its own device
    # happened to finish setting up. The server sends the already-elapsed time
    # rather than a timestamp, so a skewed device clock cannot shift it.
    elapsed = _elapsed_since_connected(call)
    if user:
        await manager.send_to_user(user.id, {
            "type": "call_connected",
            "call_id": call.id,
            "elapsed_seconds": elapsed,
        })
    return {"status": "ready", "max_seconds": max_seconds, "elapsed_seconds": elapsed}


@router.post("/{call_id}/recording/start")
async def start_call_recording(call_id: int, db: Session = Depends(get_db), current=Depends(get_current_participant)):
    call = db.query(Call).filter(Call.id == call_id).first()
    if not call:
        raise HTTPException(status_code=404, detail="Call not found")
    is_participant = (
        (isinstance(current, User) and call.caller_user_id == current.id) or
        (isinstance(current, Listener) and call.callee_listener_id == current.id)
    )
    if not is_participant:
        raise HTTPException(status_code=403, detail="Not a participant of this call")
    if not is_recording_enabled(db):
        return {"status": "disabled"}
    existing = db.query(CallRecording).filter(
        CallRecording.call_id == call_id,
        CallRecording.status.in_(("recording", "pending")),
    ).first()
    if existing:
        return {"egress_id": existing.egress_id, "status": existing.status}
    output_path = f"/out/{call.room_name}.ogg"
    # The actual LiveKit start_room_composite_egress call is queued rather than
    # made directly here, so this endpoint (and therefore call setup) never
    # waits on it. A background worker spaces out consecutive starts to avoid
    # LiveKit RPC timeouts under burst conditions; see app/utils/livekit_egress.py.
    recording = CallRecording(call_id=call_id, egress_id=None, room_name=call.room_name, file_path=output_path, status="pending")
    db.add(recording)
    db.commit()
    try:
        await enqueue_egress_start(call_id, call.room_name, output_path)
    except Exception as e:
        print(f"[EGRESS ERROR] Failed to enqueue recording start for call {call_id}: {e}")
        recording.status = "failed"
        db.commit()
        return {"status": "failed"}
    return {"status": "pending"}


@router.post("/{call_id}/reject")
async def reject_call(call_id: int, db: Session = Depends(get_db), current_listener: Listener = Depends(get_current_listener)):
    call = db.query(Call).filter(Call.id == call_id, Call.callee_listener_id == current_listener.id).first()
    if not call:
        raise HTTPException(status_code=404, detail="Call not found")
    if call.status in ("rejected", "ended", "cancelled", "missed"):
        return {"status": call.status}
    if call.status != "ringing":
        raise HTTPException(status_code=400, detail="Call is not in a rejectable state")
    call.status = "rejected"
    db.commit()
    delete_room_background(call.room_name)
    from app.routers.chat import record_call_message
    await record_call_message(
        db,
        user_id=call.caller_user_id,
        listener_id=call.callee_listener_id,
        call_id=call.id,
        call_type=call.call_type,
        call_status="declined",
    )
    user = db.query(User).filter(User.id == call.caller_user_id).first()
    if user:
        _push_in_background(send_call_rejected, user, call_id)
    return {"status": "rejected"}

async def reject_ringing_calls_for_listener(db: Session, listener_id: int) -> int:
    from app.routers.chat import record_call_message
    ringing = db.query(Call).filter(Call.callee_listener_id == listener_id, Call.status == "ringing").all()
    listener = db.query(Listener).filter(Listener.id == listener_id).first()
    handled = 0
    for call in ringing:
        claimed = db.query(Call).filter(Call.id == call.id, Call.status == "ringing").update(
            {"status": "missed"}, synchronize_session=False
        )
        db.commit()
        if not claimed:
            continue
        handled += 1
        delete_room_background(call.room_name)
        await record_call_message(
            db,
            user_id=call.caller_user_id,
            listener_id=call.callee_listener_id,
            call_id=call.id,
            call_type=call.call_type,
            call_status="missed",
        )
        user = db.query(User).filter(User.id == call.caller_user_id).first()
        if user:
            _push_in_background(send_call_rejected, user, call.id)
        if listener:
            _push_in_background(send_call_cancelled, listener, call.id)
    return handled
@router.post("/{call_id}/cancel")
async def cancel_call(call_id: int, db: Session = Depends(get_db), current_user: User = Depends(get_current_user)):
    call = db.query(Call).filter(Call.id == call_id, Call.caller_user_id == current_user.id).first()
    if not call:
        raise HTTPException(status_code=404, detail="Call not found")
    if call.status in ("rejected", "ended", "cancelled", "missed"):
        return {"status": call.status}
    call.status = "cancelled"
    db.commit()
    delete_room_background(call.room_name)
    from app.routers.chat import record_call_message
    await record_call_message(
        db,
        user_id=call.caller_user_id,
        listener_id=call.callee_listener_id,
        call_id=call.id,
        call_type=call.call_type,
        call_status="cancelled",
    )
    listener = db.query(Listener).filter(Listener.id == call.callee_listener_id).first()
    if listener:
        _push_in_background(send_call_cancelled, listener, call_id)
    return {"status": "cancelled"}

@router.post("/{call_id}/timeout")
async def timeout_call(call_id: int, db: Session = Depends(get_db), current_user: User = Depends(get_current_user)):
    """Called by the caller's app when the listener has not responded within the ringing window.
    Marks the call as missed (distinct from a user-initiated cancel or listener rejection)."""
    call = db.query(Call).filter(Call.id == call_id, Call.caller_user_id == current_user.id).first()
    if not call:
        raise HTTPException(status_code=404, detail="Call not found")
    if call.status in ("rejected", "ended", "cancelled", "missed", "accepted"):
        return {"status": call.status}
    updated = db.query(Call).filter(Call.id == call_id, Call.status == "ringing").update(
        {"status": "missed"}, synchronize_session=False
    )
    db.commit()
    if not updated:
        db.refresh(call)
        return {"status": call.status}
    delete_room_background(call.room_name)
    from app.routers.chat import record_call_message
    await record_call_message(
        db,
        user_id=call.caller_user_id,
        listener_id=call.callee_listener_id,
        call_id=call.id,
        call_type=call.call_type,
        call_status="missed",
    )
    listener = db.query(Listener).filter(Listener.id == call.callee_listener_id).first()
    if listener:
        _push_in_background(send_call_missed, listener, call_id, caller_name=current_user.name)
    return {"status": "missed"}


@router.post("/{call_id}/end")
async def end_call(call_id: int, db: Session = Depends(get_db), current=Depends(get_current_participant)):
    call = db.query(Call).filter(Call.id == call_id).first()
    if not call:
        raise HTTPException(status_code=404, detail="Call not found")
    is_participant = (
        (isinstance(current, User) and call.caller_user_id == current.id) or
        (isinstance(current, Listener) and call.callee_listener_id == current.id)
    )
    if not is_participant:
        raise HTTPException(status_code=403, detail="Not a participant of this call")
    await finalize_abandoned_call(db, call)
    return {"status": "ended"}


async def finalize_abandoned_call(
    db: Session,
    call: Call,
    override_seconds: int | None = None,
    stop_egress: bool = True,
    notify_user: bool = True,
    notify_listener: bool = True,
):
    already_ended = call.status == "ended"
    prev_status = call.status
    claimed = db.query(Call).filter(Call.id == call.id, Call.status != "ended").update(
        {"status": "ended"}, synchronize_session=False
    )
    db.commit()
    if claimed == 0 and not (already_ended and override_seconds is not None):
        return False
    db.refresh(call)

    if claimed and prev_status == "accepted":
        # The listener was showing as "In call" to other users while this call
        # was live — flip them back to their normal online/offline status now
        # that it has ended.
        await manager.broadcast_to_all_users({
            "type": "listener_call_status",
            "listener_id": call.callee_listener_id,
            "is_in_call": False,
        })

    duration = 0
    if call.connected_at:
        duration = _compute_call_duration(call, override_seconds=override_seconds)
        await _finalize_call_billing(db, call, duration)
    db.commit()

    if claimed == 0:
        return False

    from app.routers.chat import record_call_message
    await record_call_message(
        db,
        user_id=call.caller_user_id,
        listener_id=call.callee_listener_id,
        call_id=call.id,
        call_type=call.call_type,
        call_status="completed" if call.connected_at else "missed",
        duration_seconds=duration,
    )

    if stop_egress:
        recording = db.query(CallRecording).filter(
            CallRecording.call_id == call.id,
            CallRecording.status.in_(("recording", "pending")),
        ).first()
        if recording:
            if recording.status == "pending":
                # Egress-start request is still queued/in-flight (spaced-out
                # background worker hasn't gotten to it yet, or is retrying).
                # There's no egress_id to stop yet; mark it cancelled so the
                # worker's own DB update (which only touches rows still in
                # "pending") no-ops harmlessly if it lands after this.
                recording.status = "cancelled"
                recording.ended_at = datetime.now(timezone.utc)
                db.commit()
            else:
                try:
                    await stop_recording(recording.egress_id)
                except Exception as e:
                    print(f"[EGRESS ERROR] Failed to stop recording for call {call.id}: {e}")
                recording.status = "ended"
                recording.ended_at = datetime.now(timezone.utc)
                db.commit()


    if notify_user:
        user = db.query(User).filter(User.id == call.caller_user_id).first()
        if user:
            _push_in_background(send_call_ended, user, call.id)

    if notify_listener:
        listener = db.query(Listener).filter(Listener.id == call.callee_listener_id).first()
        if listener:
            _push_in_background(send_call_ended, listener, call.id)

    return True


@router.get("/{call_id}/status")
def call_status(call_id: int, db: Session = Depends(get_db), current_user: User = Depends(get_current_user)):
    """Caller-side polling fallback for the `call_accepted` signal.

    Both the websocket event and the push can be lost, which would leave the
    caller stuck on the ringing screen. Returns the same token, only to the
    authenticated caller of this call, as soon as the listener has accepted —
    waiting for `connected_at` here used to hold the caller back until the
    listener had finished joining the room.
    """
    call = db.query(Call).filter(Call.id == call_id, Call.caller_user_id == current_user.id).first()
    if not call:
        raise HTTPException(status_code=404, detail="Call not found")
    response = {"status": call.status, "call_type": call.call_type}
    if call.status == "accepted":
        response["room_name"] = call.room_name
        response["token"] = generate_token(call.room_name, f"user-{current_user.id}", current_user.name)
        response["livekit_url"] = settings.livekit_url
        if call.connected_at:
            response["elapsed_seconds"] = _elapsed_since_connected(call)
    return response


@router.get("/{call_id}/listener-status")
async def listener_call_status(call_id: int, db: Session = Depends(get_db), current_listener: Listener = Depends(get_current_listener)):
    """Lets the listener app confirm a call is still actually ringing before
    showing the incoming-call UI — a `call` push can arrive after the ringing
    window has already expired server-side (e.g. delivered late on reconnect
    after being offline), and by then the call may already be `missed` or
    `cancelled`."""
    call = db.query(Call).filter(Call.id == call_id, Call.callee_listener_id == current_listener.id).first()
    if not call:
        raise HTTPException(status_code=404, detail="Call not found")
    if call.status == "ringing" and not current_listener.effective_online:
        await reject_ringing_calls_for_listener(db, current_listener.id)
        db.refresh(call)
    return {"status": call.status}


@router.get("/{call_id}/coin-status")
def coin_status(call_id: int, db: Session = Depends(get_db), current_user: User = Depends(get_current_user)):
    call = db.query(Call).filter(Call.id == call_id, Call.caller_user_id == current_user.id).first()
    if not call:
        raise HTTPException(status_code=404, detail="Call not found")
    # Asked for by the caller right after joining the room, by which point the
    # first minute has usually already been billed - so this has to include the
    # time that minute paid for, not just what the remaining balance buys.
    max_seconds = remaining_call_seconds(db, current_user, call, _elapsed_since_connected(call))
    return {"coins": current_user.coins, "max_seconds": max_seconds}

@router.post("/{call_id}/coin-exceeded")
async def coin_exceeded(call_id: int, db: Session = Depends(get_db), current_user: User = Depends(get_current_user)):
    call = db.query(Call).filter(Call.id == call_id, Call.caller_user_id == current_user.id).first()
    if not call:
        raise HTTPException(status_code=404, detail="Call not found")
    listener = db.query(Listener).filter(Listener.id == call.callee_listener_id).first()
    claimed = await finalize_abandoned_call(db, call, notify_user=False, notify_listener=False)
    if claimed and listener:
        _push_in_background(send_call_coin_exceeded, listener, call_id)
    return {"status": "ended"}

@router.post("/livekit/webhook")
async def livekit_webhook(request: Request, db: Session = Depends(get_db)):
    raw_body = await request.body()
    auth_header = request.headers.get("Authorization", "")
    try:
        receiver = livekit_api.WebhookReceiver(livekit_api.TokenVerifier(settings.livekit_api_key, settings.livekit_api_secret))
        event_data = receiver.receive(raw_body.decode("utf-8"), auth_header)
    except Exception as e:
        print("WEBHOOK AUTH FAIL:", repr(e))
        raise HTTPException(status_code=401, detail="Invalid webhook signature")

    if event_data.event != "room_finished":
        return {"ok": True}
    room = event_data.room
    room_name = room.name if room else None
    livekit_duration = getattr(room, "duration", None) if room else None
    call = db.query(Call).filter(Call.room_name == room_name).first()
    if not call:
        return {"ok": True}
    await finalize_abandoned_call(db, call, override_seconds=livekit_duration, stop_egress=False)
    return {"ok": True}


@router.get("/user/history", response_model=list[CallHistoryOut])
def user_call_history(before_id: int | None = None, limit: int = 25, db: Session = Depends(get_db), current_user: User = Depends(get_current_user)):
    limit = max(1, min(limit, 100))
    query = db.query(Call).filter(Call.caller_user_id == current_user.id)
    if before_id is not None:
        query = query.filter(Call.id < before_id)
    calls = query.order_by(Call.id.desc()).limit(limit).all()
    listener_ids = {c.callee_listener_id for c in calls if c.callee_listener_id}
    listeners_by_id = {l.id: l for l in db.query(Listener).filter(Listener.id.in_(listener_ids)).all()}
    badge_tag_ids = {l.badge_tag_id for l in listeners_by_id.values() if l.badge_tag_id}
    badge_tags_by_id = {}
    if badge_tag_ids:
        for t in db.query(ListenerBadgeTag).filter(ListenerBadgeTag.id.in_(badge_tag_ids)).all():
            badge_tags_by_id[t.id] = {"id": t.id, "name": t.name, "color": t.color}
    result = []
    for c in calls:
        listener = listeners_by_id.get(c.callee_listener_id)
        display_status = "not_answered" if c.status == "missed" else c.status
        result.append(CallHistoryOut(
            id=c.id, room_name=c.room_name, user_id=current_user.id, user_name=current_user.name,
            listener_id=c.callee_listener_id, listener_name=listener.name if listener else "Unknown",
            call_type=c.call_type, status=display_status, duration_seconds=c.duration_seconds,
            coins_deducted=c.coins_deducted, created_at=c.created_at, connected_at=c.connected_at,
            other_party_photo_url=listener.photo_url if listener else None,
            badge_tag=badge_tags_by_id.get(listener.badge_tag_id) if listener else None,
        ))
    return result

@router.get("/listener/history", response_model=list[CallHistoryOut])
def listener_call_history(before_id: int | None = None, limit: int = 25, db: Session = Depends(get_db), current_listener: Listener = Depends(get_current_listener)):
    limit = max(1, min(limit, 100))
    query = db.query(Call).filter(Call.callee_listener_id == current_listener.id)
    if before_id is not None:
        query = query.filter(Call.id < before_id)
    calls = query.order_by(Call.id.desc()).limit(limit).all()
    user_ids = {c.caller_user_id for c in calls if c.caller_user_id}
    users_by_id = {u.id: u for u in db.query(User).filter(User.id.in_(user_ids)).all()}
    result = []
    for c in calls:
        user = users_by_id.get(c.caller_user_id)
        display_status = "missed" if c.status == "cancelled" else c.status
        result.append(CallHistoryOut(
            id=c.id, room_name=c.room_name, user_id=c.caller_user_id, user_name=user.name if user else "Unknown",
            listener_id=current_listener.id, listener_name=current_listener.name,
            call_type=c.call_type, status=display_status, duration_seconds=c.duration_seconds,
            coins_deducted=c.coins_deducted, created_at=c.created_at, connected_at=c.connected_at,
            other_party_photo_url=user.photo_url if user else None,
        ))
    return result


@router.get("/{call_id}/summary", response_model=CallSummaryOut)
def call_summary(call_id: int, db: Session = Depends(get_db), current_user: User = Depends(get_current_user)):
    call = db.query(Call).filter(Call.id == call_id, Call.caller_user_id == current_user.id).first()
    if not call:
        raise HTTPException(status_code=404, detail="Call not found")
    listener = db.query(Listener).filter(Listener.id == call.callee_listener_id).first()
    existing = db.query(CallRating).filter(CallRating.call_id == call_id).first()
    badge_tag = None
    if listener and listener.badge_tag_id:
        t = db.query(ListenerBadgeTag).filter(ListenerBadgeTag.id == listener.badge_tag_id).first()
        if t:
            badge_tag = {"id": t.id, "name": t.name, "color": t.color}
    return CallSummaryOut(
        call_id=call.id, listener_id=call.callee_listener_id,
        listener_name=listener.name if listener else "Unknown",
        listener_photo_url=listener.photo_url if listener else None,
        duration_seconds=call.duration_seconds, coins_deducted=call.coins_deducted,
        existing_rating=existing.rating if existing else None,
        existing_review=existing.review if existing else None,
        badge_tag=badge_tag,
    )

@router.post("/{call_id}/rate")
async def rate_call(call_id: int, payload: CallRatingSubmit, db: Session = Depends(get_db), current_user: User = Depends(get_current_user)):
    if payload.rating < 1 or payload.rating > 5:
        raise HTTPException(status_code=400, detail="Rating must be between 1 and 5")
    call = db.query(Call).filter(Call.id == call_id, Call.caller_user_id == current_user.id).first()
    if not call:
        raise HTTPException(status_code=404, detail="Call not found")
    existing = db.query(CallRating).filter(CallRating.call_id == call_id).first()
    if existing:
        existing.rating = payload.rating
        existing.review = payload.review
    else:
        existing = CallRating(
            call_id=call_id, user_id=current_user.id, listener_id=call.callee_listener_id,
            rating=payload.rating, review=payload.review,
        )
        db.add(existing)
    db.commit()

    from sqlalchemy import func as sqlfunc
    avg_rating = db.query(sqlfunc.avg(CallRating.rating)).filter(CallRating.listener_id == call.callee_listener_id).scalar()
    rating_count = db.query(sqlfunc.count(CallRating.id)).filter(CallRating.listener_id == call.callee_listener_id).scalar()
    await manager.broadcast_to_all_users({
        "type": "listener_rating_updated",
        "listener_id": call.callee_listener_id,
        "avg_rating": round(avg_rating, 1) if avg_rating else None,
        "rating_count": rating_count or 0,
    })
    return {"status": "ok"}

@router.get("/listener/reviews", response_model=list[ListenerReviewOut])
def listener_reviews(db: Session = Depends(get_db), current_listener: Listener = Depends(get_current_listener)):
    ratings = db.query(CallRating).filter(
        CallRating.listener_id == current_listener.id
    ).order_by(CallRating.created_at.desc()).limit(200).all()
    user_ids = {r.user_id for r in ratings}
    users_by_id = {u.id: u for u in db.query(User).filter(User.id.in_(user_ids)).all()} if user_ids else {}
    result = []
    for r in ratings:
        user = users_by_id.get(r.user_id)
        result.append(ListenerReviewOut(
            user_name=user.name if user else "Unknown",
            user_photo_url=user.photo_url if user else None,
            rating=r.rating,
            review=r.review,
            created_at=r.created_at,
        ))
    return result