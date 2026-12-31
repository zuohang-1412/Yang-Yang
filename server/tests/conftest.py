from contextlib import contextmanager
from uuid import uuid4

import pytest
from alembic import command
from alembic.config import Config
from fastapi.testclient import TestClient
from sqlalchemy import create_engine
from sqlalchemy.schema import CreateSchema, DropSchema

from yangyang.config import Settings
from yangyang.main import create_app


@pytest.fixture(scope="session")
def engine():
    with isolated_database() as db:
        yield db


@contextmanager
def isolated_database():
    settings = Settings.local()
    schema = f"test_{uuid4().hex}"
    admin = create_engine(settings.database)
    with admin.begin() as conn:
        conn.execute(CreateSchema(schema))
    db = create_engine(settings.database, connect_args={"options": f"-csearch_path={schema}"})
    try:
        cfg = Config("alembic.ini")
        with db.begin() as conn:
            cfg.attributes["connection"] = conn
            command.upgrade(cfg, "head")
            command.check(cfg)
            command.downgrade(cfg, "base")
            command.upgrade(cfg, "head")
        yield db
    finally:
        db.dispose()
        with admin.begin() as conn:
            conn.execute(DropSchema(schema, cascade=True))
        admin.dispose()


@pytest.fixture
def client(engine):
    with TestClient(create_app(engine=engine)) as http:
        yield http


@pytest.fixture
def accepted(monkeypatch):
    from yangyang import access

    evidence = dict.fromkeys(access.CORE + access.COMMUNITY, True)
    monkeypatch.setattr(access, "evidence", lambda: evidence)
    return evidence
