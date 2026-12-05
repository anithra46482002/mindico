from alembic import op
import sqlalchemy as sa

revision = "lstcredaud01"
down_revision = "lstcredit0001"
branch_labels = None
depends_on = None


def upgrade():
    op.create_table(
        "listener_credit_audit_logs",
        sa.Column("id", sa.Integer(), primary_key=True),
        sa.Column("admin_id", sa.Integer(), sa.ForeignKey("admin_users.id"), nullable=True),
        sa.Column("admin_username", sa.String(), nullable=True),
        sa.Column("details", sa.Text(), nullable=False),
        sa.Column("created_at", sa.DateTime(timezone=True), server_default=sa.func.now()),
    )
    op.create_index("ix_listener_credit_audit_logs_id", "listener_credit_audit_logs", ["id"])


def downgrade():
    op.drop_index("ix_listener_credit_audit_logs_id", table_name="listener_credit_audit_logs")
    op.drop_table("listener_credit_audit_logs")
