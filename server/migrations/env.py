from alembic import context
from sqlalchemy import create_engine

from yangyang import (
    health,  # noqa: F401
    stories,  # noqa: F401
)
from yangyang.care import models as care_models  # noqa: F401
from yangyang.children import binding  # noqa: F401
from yangyang.children import models as child_models  # noqa: F401
from yangyang.config import Settings
from yangyang.database import Base
from yangyang.family import (
    allowance,  # noqa: F401
    assign,  # noqa: F401
    assistance,  # noqa: F401
    backups,  # noqa: F401
    child_works,  # noqa: F401
    collaboration,  # noqa: F401
    delegated,  # noqa: F401
    elder_models,  # noqa: F401
    elder_web,  # noqa: F401
    excerpts,  # noqa: F401
    exchanges,  # noqa: F401
    expenses,  # noqa: F401
    family_groups,  # noqa: F401
    focus,  # noqa: F401
    gift_api,  # noqa: F401
    interests,  # noqa: F401
    language,  # noqa: F401
    legacy,  # noqa: F401
    legacy_review,  # noqa: F401
    life,  # noqa: F401
    medicine,  # noqa: F401
    museum,  # noqa: F401
    oral_history,  # noqa: F401
    permissions,  # noqa: F401
    shared_review,  # noqa: F401
    shelf,  # noqa: F401
    story_links,  # noqa: F401
    weekend,  # noqa: F401
)
from yangyang.family import models as family_models  # noqa: F401
from yangyang.identity import cards, models, personal_entries, records  # noqa: F401


def migrate(connection):
    context.configure(connection=connection, target_metadata=Base.metadata)
    with context.begin_transaction():
        context.run_migrations()


connection = context.config.attributes.get("connection")
if connection is not None:
    migrate(connection)
else:
    with create_engine(Settings.local().database).connect() as connection:
        migrate(connection)
