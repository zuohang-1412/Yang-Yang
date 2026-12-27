"""为 child_works_test.dart 建立两位仍协助的家长和孩子。每组占连续七个编号，四位长辈逐个接受邀请。"""

import os
import sys
from uuid import uuid4

from fastapi.testclient import TestClient
from sqlalchemy import create_engine, text

from tests.support import bearer
from tests.test_child_roles import actor_id, manage, verify
from tests.test_elder_invitations import KINDS, draft, respond, send_elder
from tests.test_invitations import register
from tests.test_parent_invitations import decide, invitation, post, setup
from yangyang.config import Settings
from yangyang.main import create_app

engine = create_engine(Settings.local().database)
with TestClient(create_app(engine=engine)) as client:
    for n in map(int, sys.argv[1:]):
        with engine.connect() as c:
            if (
                os.getenv("YY_ENV") != "test"
                or c.scalar(text("select current_schema()")) != "yy266"
                or not 1000 <= n <= 9993
            ):
                raise RuntimeError("仅限独立测试 schema 和四位样本号")
        parent, other, _ = setup(client, engine, n)
        decide(client, other, invitation(client, parent), "father")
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
        elders = [register(client, n + i) for i in range(3, 7)]
        count = text(
            "select count(*),count(account_id) from memberships join people using(person_id) "
            "where family_id=(select family_id from memberships where person_id=:k)"
        )
        for role, elder in zip(KINDS, elders, strict=True):
            respond(client, elder, send_elder(client, parent, draft(client, parent, elder, role)))
        with engine.connect() as c:
            assert c.execute(count, {"k": kid}).one() == (7, 6)
        card = client.get("/v1/growth", headers=bearer(parent)).json()["items"][0]
        post(
            client,
            parent,
            "/v1/growth/reading",
            {"ticket": card["ticket"], "requestId": str(uuid4()), "quote": "小船靠岸了"},
        )
        post(
            client,
            parent,
            "/v1/growth",
            {"ticket": card["ticket"], "activity": "height", "amount": 1213},
        )
        for u in [parent, other, *elders]:
            assert client.delete("/v1/session", headers=bearer(u)).status_code == 204
        print(n, "7/6, unbound")
