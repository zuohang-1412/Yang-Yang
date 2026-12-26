"""仅限回环临时库。先启动本脚本，等待就绪再将 Flutter expanded 日志写入新文件。"""

import os
import time
from argparse import ArgumentParser
from pathlib import Path
from uuid import uuid4

from fastapi.testclient import TestClient
from sqlalchemy import create_engine, text

from yangyang.config import Settings
from yangyang.main import create_app

from .support import bearer
from .test_child_registration import CREATE, form
from .test_child_roles import actor_id, verify
from .test_parent_invitations import home
from .test_solo import SOLO, permit, post


def seed(engine, client, suffix):
    def register(prefix):
        result = client.post(
            "/v1/registrations",
            json={
                "phone": f"{prefix}{suffix:02d}",
                "password": os.environ["YY_FIXTURE_PASSWORD"],
                "device": "ios",
                "nickname": "虚构小禾",
            },
        )
        result.raise_for_status()
        return result.json()

    parent = register("199002350")
    kid = register("199002351")
    post(client, parent, SOLO, permit(engine, parent) | {"nickname": "虚构小禾"})
    ticket = client.get("/v1/growth", headers=bearer(parent)).json()["items"][0]["ticket"]
    post(
        client,
        parent,
        "/v1/growth/measurements",
        {
            "ticket": ticket,
            "requestId": str(uuid4()),
            "measured": "2025-12-01T07:09+08:00",
            "cm": "102.0",
            "kg": "16.25",
            "confirmed": True,
        },
    )
    with engine.begin() as db:
        actor = actor_id(db, parent)
        person = db.scalar(
            text("select child_id from child_managers where account_id=:id"), {"id": actor}
        )
        account = actor_id(db, kid)
        verify(db, person, actor)
        db.execute(
            text(
                "update child_origins set birth_date=current_date-interval '15 years' where child_id=:p"
            ),
            {"p": person},
        )
    post(
        client,
        parent,
        CREATE,
        form(client, engine, parent, home(client, parent), "father") | {"nickname": "虚构小禾"},
    )
    return {"p": person, "b": account}


def main():
    parser = ArgumentParser()
    parser.add_argument("suffix", type=int, choices=range(100))
    parser.add_argument("log", type=Path)
    args = parser.parse_args()
    url = Settings.local().database
    if (
        os.getenv("YY_ENV") != "test"
        or url.host != "127.0.0.1"
        or url.port != 55235
        or args.log.exists()
    ):
        raise RuntimeError("仅限本版独立测试库和全新日志")
    engine = create_engine(url)
    with engine.begin() as db:
        if db.scalar(text("select current_schema()")) != "yy235":
            raise RuntimeError("需要独立 yy235 测试 schema")
    with TestClient(create_app(engine=engine)) as client:
        params = seed(engine, client, args.suffix)
    print("虚构家庭已就绪", flush=True)
    for _ in range(600):
        if args.log.exists() and "YY235_BIND" in args.log.read_text(errors="replace"):
            break
        time.sleep(0.5)
    else:
        raise TimeoutError("未收到绑定标记")
    with engine.begin() as db:
        db.execute(text("update people set account_id=null where account_id=:b"), params)
        row = db.execute(
            text("update people set account_id=:b where person_id=:p and account_id is null"),
            params,
        )
        if row.rowcount != 1:
            raise RuntimeError("对象发生变化")


if __name__ == "__main__":
    main()
