from alembic import op
import sqlalchemy as sa

revision = "rmgift0001"
down_revision = "lststatus001"
branch_labels = None
depends_on = None


def upgrade():
    bind = op.get_bind()
    inspector = sa.inspect(bind)
    tables = set(inspector.get_table_names())

    if "chat_messages" in tables:
        op.execute("DELETE FROM chat_messages WHERE message_type = 'gift'")
        cols = {c["name"] for c in inspector.get_columns("chat_messages")}
        for col in ("gift_id", "gift_name", "gift_icon", "gift_coins"):
            if col in cols:
                op.drop_column("chat_messages", col)

    for table in ("gift_transactions", "gift_audit_logs", "gifts"):
        if table in tables:
            op.drop_table(table)


def downgrade():
    pass
