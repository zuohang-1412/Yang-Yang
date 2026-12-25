import sqlalchemy as sa
from alembic import op

revision = "0079"
down_revision = "0078"


def upgrade():
    op.add_column("people", sa.Column("family_avatar_photo", sa.Text()))
    op.create_table(
        "private_records",
        sa.Column(
            "owner",
            sa.Uuid(),
            sa.ForeignKey("accounts.account_id", ondelete="CASCADE"),
            primary_key=True,
        ),
        sa.Column("kind", sa.String(5), primary_key=True),
        sa.Column("record", sa.Uuid(), primary_key=True),
        sa.Column("version", sa.Integer(), nullable=False),
        sa.Column("payload", sa.Text(), nullable=False),
        sa.Column("video", sa.String(64), nullable=False),
    )
    op.create_table(
        "private_video_blocks",
        sa.Column(
            "owner",
            sa.Uuid(),
            sa.ForeignKey("accounts.account_id", ondelete="CASCADE"),
            primary_key=True,
        ),
        sa.Column("record", sa.Uuid(), primary_key=True),
        sa.Column("video", sa.String(64), primary_key=True),
        sa.Column("part", sa.Integer(), primary_key=True),
        sa.Column("data", sa.LargeBinary(), nullable=False),
    )


def downgrade():
    op.drop_table("private_video_blocks")
    op.drop_table("private_records")
    op.drop_column("people", "family_avatar_photo")
