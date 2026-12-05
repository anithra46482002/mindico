from alembic import op
import sqlalchemy as sa

revision = "recen0001"
down_revision = "upiwd0001"
branch_labels = None
depends_on = None


def upgrade():
    op.add_column(
        "app_settings",
        sa.Column("recording_enabled", sa.Boolean(), nullable=False, server_default=sa.true()),
    )


def downgrade():
    op.drop_column("app_settings", "recording_enabled")
