"""只为隔离模拟器测试创建虚构跨家档案。"""

import os
import sys

from fastapi.testclient import TestClient
from sqlalchemy import create_engine, text

from yangyang.config import Settings
from yangyang.main import create_app

from .test_home_joins import act, actor_id, listing, setup_join

engine = create_engine(Settings.local().database)
with engine.connect() as conn:
    if os.getenv("YY_ENV") != "test" or conn.scalar(text("select current_schema()")) != "yy715":
        raise RuntimeError("仅可在独立 yy715 测试库执行")

with TestClient(create_app(engine=engine)) as client:
    for number in sys.argv[1:]:
        a, m, g, k, r = setup_join(client, engine, int(number))
        act(client, m, r, "select", listing(client, m)["choices"][0]["authorization"])
        for user in [g, m]:
            act(client, user, r, "approve")
        with engine.begin() as c:
            c.execute(
                text("insert into child_managers(child_id,account_id,role) values (:k,:a,'joint')"),
                {"k": k, "a": actor_id(c, a)},
            )
