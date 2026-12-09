from alembic import op
import sqlalchemy as sa

revision = "lstcomm0001"
down_revision = "recen0001"
branch_labels = None
depends_on = None


def upgrade():
    # Nullable, no default: existing listeners keep NULL (no rate assigned); new listeners must be given one by the admin.
    op.add_column("listeners", sa.Column("commission_rate", sa.Numeric(5, 2), nullable=True))


def downgrade():
    op.drop_column("listeners", "commission_rate")
