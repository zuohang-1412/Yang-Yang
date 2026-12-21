"""为 binding_test.dart 在独立本地测试库中准备虚构家庭。"""

import os
from argparse import ArgumentParser

from fastapi.testclient import TestClient
from sqlalchemy import create_engine, text

from tests.support import credentials
from tests.test_child_roles import actor_id, verify
from tests.test_solo import SOLO, permit, post
from yangyang.config import Settings
from yangyang.main import create_app

parser = ArgumentParser()
parser.add_argument(
    "fixtures", nargs="+", type=int, choices=range(1000, 10000), metavar="四位测试编号"
)
fixtures = parser.parse_args().fixtures
engine = create_engine(Settings.local().database)
with engine.connect() as conn:
    if (
        os.environ.get("YY_ENV") != "test"
        or conn.scalar(text("select current_schema()")) == "public"
    ):
        raise RuntimeError("请设置 YY_ENV=test 并使用独立测试 schema")

with TestClient(create_app(engine=engine)) as client:
    for n in fixtures:
        parent = client.post("/v1/registrations", json=credentials(n) | {"nickname": "小禾"}).json()
        post(client, parent, SOLO, permit(engine, parent) | {"nickname": "豆豆"})
        with engine.begin() as c:
            a = actor_id(c, parent)
            kid = c.scalar(
                text("select child_id from child_managers where account_id=:a"), {"a": a}
            )
            verify(c, kid, a)
            c.execute(
                text(
                    "update child_origins set birth_date=current_date-interval '9 years' where child_id=:k"
                ),
                {"k": kid},
            )
            c.execute(
                text(
                    "insert into growth_entries(entry_id,member_ref,author,activity) select gen_random_uuid(),member_ref,:a,'reading' from memberships where person_id=:k"
                ),
                {"a": a, "k": kid},
            )
            print(n, str(kid)[-6:])
