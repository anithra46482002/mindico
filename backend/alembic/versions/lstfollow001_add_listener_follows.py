from alembic import op
import sqlalchemy as sa

revision = "lstfollow001"
down_revision = "gndr0pref001"
branch_labels = None
depends_on = None


def upgrade():
    op.create_table(
        "listener_follows",
        sa.Column("id", sa.Integer(), primary_key=True),
        sa.Column("user_id", sa.Integer(), sa.ForeignKey("users.id", ondelete="CASCADE"), nullable=False),
        sa.Column("listener_id", sa.Integer(), sa.ForeignKey("listeners.id", ondelete="CASCADE"), nullable=False),
        sa.Column("created_at", sa.DateTime(timezone=True), server_default=sa.func.now()),
    )
    op.create_index("ix_listener_follows_id", "listener_follows", ["id"])
    op.create_index("ix_listener_follows_user_id", "listener_follows", ["user_id"])
    op.create_index("ix_listener_follows_listener_id", "listener_follows", ["listener_id"])
    op.create_index("ux_listener_follows_pair", "listener_follows", ["user_id", "listener_id"], unique=True)


def downgrade():
    op.drop_index("ux_listener_follows_pair", table_name="listener_follows")
    op.drop_index("ix_listener_follows_listener_id", table_name="listener_follows")
    op.drop_index("ix_listener_follows_user_id", table_name="listener_follows")
    op.drop_index("ix_listener_follows_id", table_name="listener_follows")
    op.drop_table("listener_follows")
