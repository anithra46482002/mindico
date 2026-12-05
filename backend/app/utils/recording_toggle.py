from sqlalchemy.orm import Session

from app.models.models import AppSettings


def is_recording_enabled(db: Session) -> bool:
    row = db.query(AppSettings.recording_enabled).first()
    if row is None:
        return True
    return bool(row[0])
