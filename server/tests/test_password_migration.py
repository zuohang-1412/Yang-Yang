import hashlib
from uuid import uuid4

from alembic import command
from alembic.config import Config
from fastapi.testclient import TestClient
from sqlalchemy import create_engine, text
from sqlalchemy.schema import CreateSchema, DropSchema

from yangyang.config import Settings
from yangyang.main import create_app


def test_upgrade_keeps_child_password_and_invalidates_legacy_sessions():
    url = Settings.local().database
    schema = f"test_{uuid4().hex}"
    admin = create_engine(url)
    with admin.begin() as connection:
        connection.execute(CreateSchema(schema))
    db = create_engine(url, connect_args={"options": f"-csearch_path={schema}"})
    try:
        ref, account, kid = uuid4(), uuid4(), uuid4()
        public = "YY0000001234"
        password = "child-password-for-tests"
        old_hash = hashlib.scrypt(password.encode(), salt=ref.bytes, n=16384, r=8, p=1)
        with db.begin() as c:
            cfg = Config("alembic.ini")
            cfg.attributes["connection"] = c
            command.upgrade(cfg, "0037")
            data = {"id": account, "ref": ref, "kid": kid, "public": public, "old": old_hash}
            for sql in [
                "insert into accounts(account_id,public_id,active) values(:id,:public,true)",
                "insert into people(person_id,account_id,nickname) values(:kid,:id,'禾')",
                """insert into child_bindings(ref,kid,actor,snapshot,votes,expires,target,password,existing,state)
                values(:ref,:kid,:id,'{}','[]',now(),:public,:old,false,'bound')""",
                """insert into device_sessions(token_key,account_id,device,expires_at)
                values('old',:id,'ios',now()+interval '1 day')""",
            ]:
                c.execute(text(sql), data)
            command.upgrade(cfg, "head")
            assert c.scalar(text("select count(*) from device_sessions")) == 0
        with TestClient(create_app(engine=db)) as client:
            response = client.post(
                "/v1/bindings/login",
                json={"publicId": public, "password": password, "device": "ios"},
            )
            assert response.json()["profile"] == {"yangyangId": public, "nickname": "禾"}
        with db.connect() as c:
            assert c.scalar(text("select password_hash from accounts")).startswith(b"v1")
            assert c.scalar(text("select password from child_bindings")) is None
    finally:
        db.dispose()
        with admin.begin() as connection:
            connection.execute(DropSchema(schema, cascade=True))
        admin.dispose()
