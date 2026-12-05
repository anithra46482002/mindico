from alembic import op
import sqlalchemy as sa

revision = "lststatus001"
down_revision = "lstrate0001"
branch_labels = None
depends_on = None


def upgrade():
    op.create_table(
        "listener_statuses",
        sa.Column("id", sa.Integer(), primary_key=True),
        sa.Column("listener_id", sa.Integer(), sa.ForeignKey("listeners.id", ondelete="CASCADE"), nullable=False),
        sa.Column("image_filename", sa.String(), nullable=False),
        sa.Column("created_at", sa.DateTime(timezone=True), server_default=sa.func.now()),
        sa.Column("expires_at", sa.DateTime(timezone=True), nullable=False),
    )
    op.create_index("ix_listener_statuses_id", "listener_statuses", ["id"])
    op.create_index("ix_listener_statuses_listener_id", "listener_statuses", ["listener_id"])
    op.create_index("ix_listener_statuses_expires_at", "listener_statuses", ["expires_at"])
    op.create_index("ix_listener_statuses_listener_expires", "listener_statuses", ["listener_id", "expires_at"])

    op.create_table(
        "listener_status_views",
        sa.Column("id", sa.Integer(), primary_key=True),
        sa.Column("status_id", sa.Integer(), sa.ForeignKey("listener_statuses.id", ondelete="CASCADE"), nullable=False),
        sa.Column("user_id", sa.Integer(), sa.ForeignKey("users.id", ondelete="CASCADE"), nullable=False),
        sa.Column("viewed_at", sa.DateTime(timezone=True), server_default=sa.func.now()),
    )
    op.create_index("ix_listener_status_views_id", "listener_status_views", ["id"])
    op.create_index("ix_listener_status_views_status_id", "listener_status_views", ["status_id"])
    op.create_index("ix_listener_status_views_user_id", "listener_status_views", ["user_id"])
    op.create_index("ux_listener_status_views_pair", "listener_status_views", ["status_id", "user_id"], unique=True)


def downgrade():
    op.drop_table("listener_status_views")
    op.drop_table("listener_statuses")
