from alembic import op
import sqlalchemy as sa

revision = "lstrate0001"
down_revision = "lstfollow001"
branch_labels = None
depends_on = None


def upgrade():
    op.create_table(
        "listener_coin_rates",
        sa.Column("id", sa.Integer(), primary_key=True),
        sa.Column("listener_id", sa.Integer(), sa.ForeignKey("listeners.id", ondelete="CASCADE"), nullable=False),
        sa.Column("audio_coins_per_minute", sa.Integer(), nullable=False),
        sa.Column("video_coins_per_minute", sa.Integer(), nullable=False),
        sa.Column("chat_message_coins", sa.Integer(), nullable=False),
        sa.Column("voice_message_coins", sa.Integer(), nullable=False),
    )
    op.create_index("ix_listener_coin_rates_id", "listener_coin_rates", ["id"])
    op.create_index("ix_listener_coin_rates_listener_id", "listener_coin_rates", ["listener_id"], unique=True)


def downgrade():
    op.drop_index("ix_listener_coin_rates_listener_id", table_name="listener_coin_rates")
    op.drop_index("ix_listener_coin_rates_id", table_name="listener_coin_rates")
    op.drop_table("listener_coin_rates")
