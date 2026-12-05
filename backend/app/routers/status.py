import asyncio
import os
import time
import uuid
from datetime import datetime, timedelta, timezone

from fastapi import APIRouter, Depends, File, HTTPException, UploadFile
from sqlalchemy.orm import Session

from app.core.database import SessionLocal, get_db
from app.core.deps import get_current_listener, get_current_user
from app.models.models import (
    Listener,
    ListenerFollow,
    ListenerStatus,
    ListenerStatusView,
    User,
)
from app.utils.media_urls import sign_media_url

STATUS_DIR = "status_images"
STATUS_TTL = timedelta(hours=24)
MAX_ACTIVE_STATUSES = 30
MAX_IMAGE_BYTES = 10 * 1024 * 1024
ALLOWED_EXTENSIONS = {".jpg", ".jpeg", ".png", ".webp"}

listener_router = APIRouter(prefix="/listener/status-images", tags=["listener-status"])
user_router = APIRouter(prefix="/user", tags=["user-status"])


def _now() -> datetime:
    return datetime.now(timezone.utc)


def _aware(value: datetime) -> datetime:
    if value.tzinfo is None:
        return value.replace(tzinfo=timezone.utc)
    return value


def _image_url(status: ListenerStatus) -> str:
    remaining = int((_aware(status.expires_at) - _now()).total_seconds())
    return sign_media_url(STATUS_DIR, status.image_filename, max(remaining, 60))


def _remove_file(filename: str) -> None:
    try:
        os.remove(os.path.join(STATUS_DIR, os.path.basename(filename)))
    except OSError:
        pass


def purge_expired_statuses(db: Session) -> None:
    expired = db.query(ListenerStatus).filter(ListenerStatus.expires_at <= _now()).all()
    for status in expired:
        _remove_file(status.image_filename)
        db.delete(status)
    if expired:
        db.commit()
    _purge_orphan_files(db)


def _purge_orphan_files(db: Session) -> None:
    if not os.path.isdir(STATUS_DIR):
        return
    cutoff = time.time() - STATUS_TTL.total_seconds() - 3600
    known = {row[0] for row in db.query(ListenerStatus.image_filename).all()}
    for name in os.listdir(STATUS_DIR):
        if name in known:
            continue
        path = os.path.join(STATUS_DIR, name)
        try:
            if os.path.isfile(path) and os.path.getmtime(path) < cutoff:
                os.remove(path)
        except OSError:
            pass


async def status_purge_loop() -> None:
    while True:
        db = SessionLocal()
        try:
            purge_expired_statuses(db)
        except Exception:
            db.rollback()
        finally:
            db.close()
        await asyncio.sleep(600)


def _active_statuses(db: Session, listener_id: int) -> list[ListenerStatus]:
    return (
        db.query(ListenerStatus)
        .filter(ListenerStatus.listener_id == listener_id, ListenerStatus.expires_at > _now())
        .order_by(ListenerStatus.created_at.asc(), ListenerStatus.id.asc())
        .all()
    )


def _status_payload(status: ListenerStatus, **extra) -> dict:
    return {
        "id": status.id,
        "image_url": _image_url(status),
        "created_at": status.created_at.isoformat() if status.created_at else None,
        "expires_at": status.expires_at.isoformat() if status.expires_at else None,
        **extra,
    }


def status_counts_by_listener(db: Session, user_id: int, listener_ids: set[int]) -> dict[int, tuple[int, int]]:
    if not listener_ids:
        return {}
    rows = (
        db.query(ListenerStatus.listener_id, ListenerStatusView.id)
        .outerjoin(
            ListenerStatusView,
            (ListenerStatusView.status_id == ListenerStatus.id)
            & (ListenerStatusView.user_id == user_id),
        )
        .filter(
            ListenerStatus.listener_id.in_(listener_ids),
            ListenerStatus.expires_at > _now(),
        )
        .all()
    )
    counts: dict[int, tuple[int, int]] = {}
    for listener_id, view_id in rows:
        total, unseen = counts.get(listener_id, (0, 0))
        counts[listener_id] = (total + 1, unseen + (1 if view_id is None else 0))
    return counts


@listener_router.post("")
async def create_status(
    file: UploadFile = File(...),
    db: Session = Depends(get_db),
    current_listener: Listener = Depends(get_current_listener),
):
    purge_expired_statuses(db)
    ext = os.path.splitext(file.filename or "")[1].lower() or ".jpg"
    if ext not in ALLOWED_EXTENSIONS:
        raise HTTPException(status_code=400, detail="Only JPG, PNG or WEBP images are allowed")
    active = _active_statuses(db, current_listener.id)
    if len(active) >= MAX_ACTIVE_STATUSES:
        raise HTTPException(status_code=400, detail="Status limit reached")
    data = await file.read()
    if not data:
        raise HTTPException(status_code=400, detail="Empty file")
    if len(data) > MAX_IMAGE_BYTES:
        raise HTTPException(status_code=400, detail="Image is too large")
    os.makedirs(STATUS_DIR, exist_ok=True)
    filename = f"status_{current_listener.id}_{uuid.uuid4().hex}{ext}"
    with open(os.path.join(STATUS_DIR, filename), "wb") as f:
        f.write(data)
    status = ListenerStatus(
        listener_id=current_listener.id,
        image_filename=filename,
        expires_at=_now() + STATUS_TTL,
    )
    db.add(status)
    db.commit()
    db.refresh(status)
    return _status_payload(status, view_count=0)


@listener_router.get("")
def my_statuses(
    db: Session = Depends(get_db),
    current_listener: Listener = Depends(get_current_listener),
):
    purge_expired_statuses(db)
    statuses = _active_statuses(db, current_listener.id)
    counts = {}
    if statuses:
        rows = (
            db.query(ListenerStatusView.status_id, ListenerStatusView.user_id)
            .filter(ListenerStatusView.status_id.in_([s.id for s in statuses]))
            .all()
        )
        for status_id, _ in rows:
            counts[status_id] = counts.get(status_id, 0) + 1
    return [_status_payload(s, view_count=counts.get(s.id, 0)) for s in statuses]


@listener_router.delete("/{status_id}")
def delete_status(
    status_id: int,
    db: Session = Depends(get_db),
    current_listener: Listener = Depends(get_current_listener),
):
    status = (
        db.query(ListenerStatus)
        .filter(ListenerStatus.id == status_id, ListenerStatus.listener_id == current_listener.id)
        .first()
    )
    if not status:
        raise HTTPException(status_code=404, detail="Status not found")
    _remove_file(status.image_filename)
    db.delete(status)
    db.commit()
    return {"status": "deleted"}


def _require_follower(db: Session, user_id: int, listener_id: int) -> None:
    follows = (
        db.query(ListenerFollow.id)
        .filter(ListenerFollow.user_id == user_id, ListenerFollow.listener_id == listener_id)
        .first()
    )
    if not follows:
        raise HTTPException(status_code=403, detail="Follow this listener to view their status")


@user_router.get("/listener/{listener_id}/status")
def listener_statuses_for_user(
    listener_id: int,
    db: Session = Depends(get_db),
    current_user: User = Depends(get_current_user),
):
    _require_follower(db, current_user.id, listener_id)
    statuses = _active_statuses(db, listener_id)
    if not statuses:
        return []
    viewed = {
        row[0]
        for row in db.query(ListenerStatusView.status_id)
        .filter(
            ListenerStatusView.user_id == current_user.id,
            ListenerStatusView.status_id.in_([s.id for s in statuses]),
        )
        .all()
    }
    return [_status_payload(s, viewed=s.id in viewed) for s in statuses]


@user_router.post("/status/{status_id}/view")
def mark_status_viewed(
    status_id: int,
    db: Session = Depends(get_db),
    current_user: User = Depends(get_current_user),
):
    status = (
        db.query(ListenerStatus)
        .filter(ListenerStatus.id == status_id, ListenerStatus.expires_at > _now())
        .first()
    )
    if not status:
        raise HTTPException(status_code=404, detail="Status not found")
    _require_follower(db, current_user.id, status.listener_id)
    exists = (
        db.query(ListenerStatusView.id)
        .filter(ListenerStatusView.status_id == status_id, ListenerStatusView.user_id == current_user.id)
        .first()
    )
    if not exists:
        db.add(ListenerStatusView(status_id=status_id, user_id=current_user.id))
        try:
            db.commit()
        except Exception:
            db.rollback()
    return {"status": "viewed"}
