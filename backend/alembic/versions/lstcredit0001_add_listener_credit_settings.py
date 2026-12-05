from alembic import op
import sqlalchemy as sa

revision = "lstcredit0001"
down_revision = "rmgift0001"
branch_labels = None
depends_on = None


def upgrade():
    op.create_table(
        "listener_credit_settings",
        sa.Column("id", sa.Integer(), primary_key=True),
        sa.Column("coins_per_rupee", sa.Float(), nullable=False, server_default="10"),
        sa.Column("audio_coins_per_minute", sa.Integer(), nullable=False, server_default="0"),
        sa.Column("video_coins_per_minute", sa.Integer(), nullable=False, server_default="0"),
        sa.Column("chat_message_coins", sa.Integer(), nullable=False, server_default="0"),
        sa.Column("voice_message_coins", sa.Integer(), nullable=False, server_default="0"),
    )
    op.create_index("ix_listener_credit_settings_id", "listener_credit_settings", ["id"])
    op.execute("INSERT INTO listener_credit_settings (coins_per_rupee) VALUES (10)")


def downgrade():
    op.drop_index("ix_listener_credit_settings_id", table_name="listener_credit_settings")
    op.drop_table("listener_credit_settings")
