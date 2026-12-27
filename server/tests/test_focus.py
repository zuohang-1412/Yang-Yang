from concurrent.futures import ThreadPoolExecutor
from threading import Barrier
from uuid import uuid4

import pytest
from fastapi import HTTPException
from sqlalchemy import text

from yangyang.family.focus import FocusAction, advance


def test_one_clock_for_all_devices():
    rows = []

    def act(action, seconds, **fields):
        advance(rows, FocusAction(action=action, revision=0, **fields), seconds * 1000)

    act("开始", 0, category="阅读", goal="读完一章")
    with pytest.raises(HTTPException):
        act("开始", 30, category="兴趣", goal="练琴")
    act("暂停", 300)
    act("继续", 900)
    act("完成", 1200)
    act("开始", 1200, category="作业", goal="算术")
    act("未完成", 2100)
    assert [r["elapsed"] for r in rows] == [600000, 900000]
    with pytest.raises(HTTPException):
        act("分享", 2200, record=str(uuid4()))


def exercise_focus(client, child, parent, other, board, engine, kid, login):
    from .support import bearer

    path = "/v1/focus"

    def act(action, revision, status=200, **kw):
        response = client.post(
            path, headers=bearer(child), json=dict(action=action, revision=revision, **kw)
        )
        assert response.status_code == status, response.text
        return response.json()

    assert client.get(path, headers=bearer(parent)).status_code == 403
    goal = {"category": "阅读", "goal": "私密"}
    act("开始", 0, **goal)
    act("开始", 0, 409, category="兴趣", goal="冲突")
    hidden = act("未完成", 1)["items"][0]["record"]
    act("开始", 2, category="作业", goal="练字")
    record = act("完成", 3)["items"][-1]["record"]
    recipient = next(
        r for r in board(child)["readers"] if r["publicId"] == parent["profile"]["yangyangId"]
    )
    act("分享", 4, 409, record=hidden, reader=[recipient])
    act("分享", 4, 409, record=record, reader=[recipient | {"family": str(uuid4())}])
    for _ in range(2):
        act("分享", 4, record=record, reader=[recipient])

    def annual(user):
        return client.get("/v1/allowance", headers=bearer(user)).json()["memories"]

    (source,) = annual(child)
    assert source["kind"] == "专注" and not annual(parent) and not annual(other)
    body = {"key": record, "kind": "专注", "peer": recipient, "year": source["year"]}
    for revision, action in enumerate(("pick", "share")):
        assert (
            client.post(
                "/v1/growth-memory",
                headers=bearer(child),
                json=body | {"revision": revision, "action": action},
            ).status_code
            == 200
        )
    with engine.begin() as c:
        c.execute(text("update child_managers set role=role where child_id=:k"), {"k": kid})
    assert annual(parent)[0]["title"] == "作业 · 练字"
    assert not annual(other)
    (item,) = board(parent)["received"]
    assert item["title"] == "作业 · 练字" and item["body"].endswith("秒")
    assert "私密" not in str(item) and not board(other)["received"]
    with engine.begin() as c:
        c.execute(
            text(
                "update child_managers set suspended_at=clock_timestamp() where child_id=:kid and role='joint'"
            ),
            {"kid": kid},
        )
    assert not board(parent)["received"]
    assert not annual(parent) and not annual(child)
    stale = client.get(path, headers=bearer(child)).json()["items"][-1]
    assert stale["granted"] and not stale["reader"]
    for _ in range(2):
        act("撤回", 5, record=record)
    assert not board(parent)["received"]
    act("分享", 4, 409, record=record, reader=[recipient])

    with engine.begin() as c:
        c.execute(
            text(
                "update child_managers set suspended_at=null where child_id=:kid and role='joint'"
            ),
            {"kid": kid},
        )
    assert not board(parent)["received"]
    second = client.post("/v1/sessions", json=login | {"device": "android"}).json()
    code = client.get("/v1/devices", headers=bearer(second)).json()["here"]["code"]
    assert (
        client.post(
            "/v1/devices",
            headers=bearer(child),
            json={"password": login["password"], "recover": False, "code": code},
        ).status_code
        == 200
    )
    barrier = Barrier(2)

    def start(user, name):
        barrier.wait(timeout=10)
        return client.post(
            path,
            headers=bearer(user),
            json={"revision": 6, "category": "兴趣", "goal": name, "action": "开始"},
        ).status_code

    with ThreadPoolExecutor(2) as pool:
        statuses = list(pool.map(start, [child, second], ["画画", "练琴"]))
    assert sorted(statuses) == [200, 409]
    assert len(act("完成", 7)["items"]) == 3
    act("开始", 8, **goal)
    for action in ("暂停", "完成"):
        assert (
            client.post(
                path, headers=bearer(second), json={"revision": 7, "action": action}
            ).status_code
            == 409
        )
    latest = client.get(path, headers=bearer(second)).json()
    assert latest["revision"] == 9 and latest["items"][-1]["state"] == "计时中"
    new = next(
        r for r in board(child)["readers"] if r["publicId"] == other["profile"]["yangyangId"]
    )
    act("分享", 9, record=record, reader=[new])
    (fresh,) = annual(child)
    assert fresh["state"] == "available"
    assert not annual(parent) and not annual(other)
    assert (
        client.post(
            "/v1/growth-memory",
            headers=bearer(child),
            json=body | {"revision": 1, "action": "share"},
        ).status_code
        == 409
    )
    for i, action in enumerate(("pick", "share")):
        assert (
            client.post(
                "/v1/growth-memory",
                headers=bearer(child),
                json=body | {"peer": new, "revision": fresh["revision"] + i, "action": action},
            ).status_code
            == 200
        )
    assert annual(other) and not annual(parent)
    privacy = "/v1/child-privacy"

    def grants(user):
        return client.get(privacy, headers=bearer(user)).json()["grants"]

    assert not grants(parent)
    shared = grants(other)
    assert len(shared) == 2 and "私密" not in str(shared)
    annual_grant = next(g for g in shared if g["kind"].startswith("年度"))
    assert client.post(privacy, headers=bearer(other), json=annual_grant).status_code == 200
    assert not annual(other) and board(other)["received"]
    (source_grant,) = grants(child)
    assert client.post(privacy, headers=bearer(child), json=source_grant).status_code == 200
    assert not board(other)["received"] and not grants(child)
    act("分享", 11, record=record, reader=[new])
    assert client.post(privacy, headers=bearer(child), json=source_grant).status_code == 409
    act("撤回", 12, record=record)
    assert not annual(child) and not annual(other)


def test_annual_boundary():
    from datetime import datetime

    from yangyang.family.allowance import focus_year

    midnight = int(datetime.fromisoformat("2026-01-01T00:00:00+08:00").timestamp() * 1000)
    assert focus_year(midnight - 1) == 2025
    assert focus_year(midnight) == 2026
