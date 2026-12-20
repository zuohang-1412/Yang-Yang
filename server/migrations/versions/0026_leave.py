from alembic import op

revision = "0026"
down_revision = "0025"
key = "care_grants_family_id_child_id_elder_id_fkey"


def upgrade():
    # 历史署名仍由 grant_id 和 link_invitation_id 追溯，已撤销的授权无需活跃关系。
    op.drop_constraint(key, "care_grants", type_="foreignkey")


def downgrade():
    cols = ["family_id", "child_id", "elder_id"]
    op.create_foreign_key(key, "care_grants", "elder_links", cols, cols)
