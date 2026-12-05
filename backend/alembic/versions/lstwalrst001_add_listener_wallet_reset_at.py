from alembic import op
import sqlalchemy as sa

revision = "lstwalrst001"
down_revision = "lstcredaud01"
branch_labels = None
depends_on = None


def upgrade():
    op.add_column("listeners", sa.Column("wallet_reset_at", sa.DateTime(timezone=True), nullable=True))


def downgrade():
    op.drop_column("listeners", "wallet_reset_at")
