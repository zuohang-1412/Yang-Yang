"""为 private_diary_test.dart 建立两位仍协助的家长和孩子。每组占连续三个编号。"""

import os
import sys

from fastapi.testclient import TestClient
from sqlalchemy import create_engine, text

from tests.support import bearer, credentials
from tests.test_binding import URL
from tests.test_child_roles import actor_id, manage, verify
from tests.test_invitations import register
from tests.test_parent_invitations import post
from tests.test_solo import SOLO, permit
from yangyang.config import Settings
from yangyang.main import create_app

engine = create_engine(Settings.local().database)
with TestClient(create_app(engine=engine)) as client:
    for n in map(int, sys.argv[1:]):
        with engine.connect() as c:
            if (
                os.getenv("YY_ENV") != "test"
                or c.scalar(text("select current_schema()")) == "public"
                or not 1000 <= n <= 9997
            ):
                raise RuntimeError("仅限独立测试 schema 和四位样本号")
        parent, other = [register(client, i) for i in (n, n + 1)]
        post(client, parent, SOLO, permit(engine, parent) | {"nickname": "豆豆"})
        with engine.begin() as c:
            a = actor_id(c, parent)
            kid = c.scalar(
                text("select child_id from child_managers where account_id=:a"), {"a": a}
            )
            for u in [parent, other]:
                verify(c, kid, actor_id(c, u))
            manage(c, kid, actor_id(c, other), "joint")
            c.execute(
                text(
                    "update child_origins set birth_date=current_date-interval '7 years' where child_id=:k"
                ),
                {"k": kid},
            )
            c.execute(
                text(
                    "insert into memberships(family_id,person_id,manages_roster) select m.family_id,p.person_id,false from memberships m,people p where m.person_id=:k and p.account_id=:a"
                ),
                {"k": kid, "a": actor_id(c, other)},
            )
        ref = client.get("/v1/home-joins", headers=bearer(parent)).json()["choices"][0][
            "authorization"
        ]
        start = post(client, parent, URL, {"authorization": ref})
        auth = credentials(n + 2)
        target = client.post(
            URL + "/accept",
            json={k: start[k] for k in ["ref", "code"]}
            | {
                "password": auth["password"],
                "phone": auth["phone"],
                "existing": False,
                "consent": True,
            },
        ).json()["target"]
        for u in [parent, other]:
            result = post(
                client, u, URL + "/review", {"ref": start["ref"], "target": target, "approve": True}
            )
        assert result["status"] == "bound"
        for u in [parent, other]:
            assert client.delete("/v1/session", headers=bearer(u)).status_code == 204
        print(n, "bound")
