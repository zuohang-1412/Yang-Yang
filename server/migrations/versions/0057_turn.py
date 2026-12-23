import sqlalchemy as sa
from alembic import op

revision = "0057"
down_revision = "0056"


def upgrade():
    op.add_column("assignments", sa.Column("previous_turn", sa.Uuid(), nullable=True))
    op.create_unique_constraint("uq_previous_turn", "assignments", ["previous_turn"])


def downgrade():
    op.drop_constraint("uq_previous_turn", "assignments", type_="unique")
    op.drop_column("assignments", "previous_turn")
