from alembic import op
import sqlalchemy as sa

revision = "upiwd0001"
down_revision = "lstwalrst001"
branch_labels = None
depends_on = None


def upgrade():
    op.add_column("listeners", sa.Column("upi_id", sa.String(), nullable=True))
    op.add_column("withdrawal_requests", sa.Column("upi_id", sa.String(), nullable=True))
    op.add_column("withdrawal_requests", sa.Column("amount_rupees", sa.Float(), nullable=True))


def downgrade():
    op.drop_column("withdrawal_requests", "amount_rupees")
    op.drop_column("withdrawal_requests", "upi_id")
    op.drop_column("listeners", "upi_id")
