import sqlalchemy as sa
from alembic import op

revision = "0094"
down_revision = "0093"


def upgrade():
    op.create_table(
        "milk_events",
        sa.Column("id", sa.Uuid(), primary_key=True),
        *[
            sa.Column(name, typ, nullable=False)
            for typ, names in [
                (sa.Uuid(), "family_id child_id author_id request_id"),
                (sa.DateTime(timezone=True), "occurred recorded"),
                (sa.String(), "author target kind last_side batch"),
                (sa.Integer(), "left_seconds right_seconds left_ml right_ml used"),
            ]
            for name in names.split()
        ],
        sa.UniqueConstraint("author_id", "request_id"),
    )


def downgrade():
    op.execute("LOCK TABLE milk_events IN ACCESS EXCLUSIVE MODE")
    if op.get_bind().scalar(sa.text("SELECT EXISTS (SELECT FROM milk_events)")):
        raise RuntimeError("仍有喂养计时或储奶记录")
    op.drop_table("milk_events")
