from concurrent.futures import ThreadPoolExecutor
from datetime import date
from uuid import uuid4

import pytest
from alembic import command
from alembic.config import Config
from sqlalchemy import text

from .conftest import isolated_database
from .support import bearer
from .test_home_joins import setup_join
from .test_parent_invitations import post


@pytest.fixture
def engine():
    # 降级保护逐表验证，不能被其他用例已写入的后续版本流水提前拦截。
    with isolated_database() as db:
        yield db


def test_measurements(client, engine):
    other, user, _, kid, _ = setup_join(client, engine, 7217)

    def cards(who):
        return client.get("/v1/growth", headers=bearer(who)).json()["items"]

    url = "/v1/growth/measurements"
    body = {
        "ticket": cards(user)[0]["ticket"],
        "requestId": str(uuid4()),
        "measured": "2025-12-01T07:09+08:00",
        "cm": "102.0",
        "kg": "16.25",
        "confirmed": True,
    }

    def send(_):
        post(client, user, url, body)

    with ThreadPoolExecutor(2) as pool:
        list(pool.map(send, range(2)))
    post(client, user, url, body | {"cm": "103"}, 409)
    post(client, other, url, body, 409)
    assert not cards(other)[0]["entries"]
    for change in [
        {"cm": "", "kg": ""},
        {"cm": "0"},
        {"kg": "12斤"},
        {"kg": "1.2345"},
        {"cm": "301"},
        {"headCm": "0"},
        {"headCm": "100.1"},
        {"headCm": "41.22"},
        {"observation": "a" * 21},
        {"observation": "a\nb"},
        {"confirmed": False},
        {"measured": "2025-02-29T12:00Z"},
        {"measured": "2099-01-01T12:00+00:00"},
        {"measured": "2025-01-01T12:00"},
    ]:
        post(client, user, url, body | change, 422)
    evening = body | {
        "requestId": str(uuid4()),
        "measured": "2025-12-01T19:09+08:00",
        "cm": "",
        "kg": "16.300",
    }
    post(client, user, url, evening)
    post(client, user, url, evening | {"requestId": str(uuid4()), "kg": "", "cm": "102"})
    rows = cards(user)[0]["entries"]
    assert len(rows) == 3
    extra = body | {
        "requestId": str(uuid4()),
        "headCm": "100.0",
        "observation": "转头" * 10,
        "cm": "300.0",
        "kg": "500.000",
    }
    post(client, user, url, extra)
    post(client, user, url, extra | {"observation": "抬头"}, 409)
    assert any("头围 100.0 cm · 发育观察 转头" in x["fact"] for x in cards(user)[0]["entries"])
    head_only = body | {
        "cm": "",
        "kg": "",
        "headCm": "42.0",
        "requestId": str(uuid4()),
        "observation": "拍手|挥手",
    }
    post(client, user, url, head_only)
    assert any(
        x["activity"] == "milestone" and x["fact"].endswith("头围 42.0 cm · 发育观察 拍手|挥手")
        for x in cards(user)[0]["entries"]
    )
    assert all(row["recorder"] == "我" for row in rows)
    assert any("体重 未记录" in x["fact"] for x in rows)
    assert any("16.300 kg" in x["fact"] and "19:09" in x["fact"] for x in rows)
    assert any("102.0 cm" in x["fact"] and "07:09" in x["fact"] for x in rows)
    with engine.begin() as c:
        c.execute(text("update child_managers set ends_at=now() where child_id=:k"), {"k": kid})
    assert not cards(user)
    post(client, user, url, head_only, 409)
    post(client, user, url, body, 409)


def test_vaccination(client, engine):
    other, user, _, kid, _ = setup_join(client, engine, 7221)

    def card():
        return client.get("/v1/growth", headers=bearer(user)).json()["items"][0]

    url = "/v1/growth/vaccinations"
    body = {
        "ticket": card()["ticket"],
        "requestId": str(uuid4()),
        "project": "星苗",
        "dose": 2,
        "given": "2025-02-28",
        "clinic": "云门诊",
    }
    for change in [
        {"dose": 0},
        {"given": "2025-02-29"},
        {"given": "2099-01-01"},
        {"project": " "},
        {"clinic": "x\ny"},
    ]:
        post(client, user, url, body | change, 422)
    post(client, other, url, body, 409)

    def send(i):
        return client.post(
            url, headers=bearer(user), json=body | {"requestId": str(uuid4())}
        ).json()

    with ThreadPoolExecutor(2) as pool:
        results = list(pool.map(send, range(2)))
    assert sorted(r["previous"] for r in results) == ["", card()["entries"][0]["fact"]]
    assert len(card()["entries"]) == 1
    second = body | {"dose": 3}
    for _ in range(2):
        assert not client.post(url, headers=bearer(user), json=second).json()["previous"]
    post(client, user, url, second | {"clinic": "另一家"}, 409)
    post(
        client,
        user,
        "/v1/growth",
        {"ticket": body["ticket"], "activity": "vaccine", "amount": 1, "vaccine": 1},
    )
    legacy = body | {"requestId": str(uuid4()), "project": "疫苗A", "dose": 1}
    assert post(client, user, url, legacy)["previous"] == "疫苗 A 第 1 剂"
    with engine.begin() as c:
        c.execute(text("update child_managers set ends_at=now() where child_id=:k"), {"k": kid})
    post(client, user, url, second, 409)


def test_clinic(client, engine):
    other, user, _, kid, _ = setup_join(client, engine, 7228)

    def card(who=user):
        return client.get("/v1/growth", headers=bearer(who)).json()["items"][0]

    url = "/v1/growth/clinic"
    first = {
        "ticket": card()["ticket"],
        "requestId": str(uuid4()),
        "revision": 0,
        "day": "2025-02-04",
    }
    post(client, user, url, first | {"day": "2030-02-29"}, 422)
    post(client, user, url, first)
    post(client, user, url, first)
    post(client, other, url, first, 409)
    assert card(other)["clinicDay"] == ""
    post(client, user, url, first | {"day": "2025-02-07"}, 409)
    edits = [
        first | {"requestId": str(uuid4()), "revision": 1, "day": d}
        for d in ["2025-02-07", "2025-02-08"]
    ]

    def send(body):
        return client.post(url, json=body, headers=bearer(user)).status_code

    with ThreadPoolExecutor(2) as pool:
        codes = list(pool.map(send, edits))
    assert sorted(codes) == [200, 409]
    post(client, user, url, first)
    assert card()["clinicDay"] == edits[codes.index(200)]["day"]
    post(client, user, url, first | {"requestId": str(uuid4()), "revision": 2, "day": ""})
    post(client, user, url, edits[codes.index(200)])
    assert card()["clinicRevision"] == 3 and not card()["clinicDay"] and not card()["entries"]

    cfg = Config("alembic.ini")
    with pytest.raises(RuntimeError, match="门诊"), engine.begin() as conn:
        cfg.attributes["connection"] = conn
        command.downgrade(cfg, "0091")
    with engine.begin() as conn:
        assert conn.scalar(text("select version_num from alembic_version")) == "0130"
        assert conn.execute(
            text(
                "select day from clinic_changes where member_ref=("
                "select member_ref from clinic_changes where operation=:op) order by revision"
            ),
            {"op": first["requestId"]},
        ).scalars().all() == [
            date.fromisoformat(first["day"]),
            date.fromisoformat(edits[codes.index(200)]["day"]),
            None,
        ]
        conn.execute(text("update child_managers set ends_at=now() where child_id=:k"), {"k": kid})
    post(client, user, url, first, 409)
    assert not client.get("/v1/growth", headers=bearer(user)).json()["items"]


def test_teeth(client, engine):
    other, user, _, kid, _ = setup_join(client, engine, 7239)

    def card(who=user):
        return client.get("/v1/growth", headers=bearer(who)).json()["items"][0]

    url = "/v1/growth/tooth"
    first = {
        "ticket": card()["ticket"],
        "requestId": str(uuid4()),
        "revision": 0,
        "source": "",
        "position": "UL1",
        "day": "2025-02-04",
    }
    for bad in [{"position": "UR6"}, {"day": "2099-02-01"}, {"day": "2025-02-29"}]:
        post(client, user, url, first | bad, 422)
    post(client, user, url, first)
    post(client, user, url, first)
    post(client, other, url, first, 409)
    assert not card(other)["teeth"]
    edits = [
        first | {"requestId": str(uuid4()), "revision": 1, "source": "UL1", "position": p}
        for p in ["LR2", "LL3"]
    ]

    def send(body):
        return client.post(url, json=body, headers=bearer(user)).status_code

    with ThreadPoolExecutor(2) as pool:
        codes = list(pool.map(send, edits))
    assert sorted(codes) == [200, 409]
    moved = edits[codes.index(200)]
    post(client, user, url, first)
    assert card()["teeth"] == [{"position": moved["position"], "day": first["day"]}]
    post(client, user, url, first | {"requestId": str(uuid4()), "revision": 2})
    post(client, user, url, moved | {"requestId": str(uuid4()), "revision": 3}, 409)
    assert len(card()["teeth"]) == 2
    cfg = Config("alembic.ini")
    with pytest.raises(RuntimeError, match="乳牙"), engine.begin() as conn:
        cfg.attributes["connection"] = conn
        command.downgrade(cfg, "0092")
    assert card()["toothRevision"] == 3
    assert card()["teeth"] == [
        {"position": p, "day": first["day"]} for p in [moved["position"], "UL1"]
    ]
    with engine.begin() as conn:
        assert conn.scalar(text("select version_num from alembic_version")) == "0130"
        rows = conn.execute(
            text(
                "select revision,source,position,day from tooth_changes where member_ref="
                "(select member_ref from tooth_changes where operation=:op) order by revision"
            ),
            {"op": first["requestId"]},
        ).all()
        day = date.fromisoformat(first["day"])
        assert rows == [
            (1, "", "UL1", day),
            (2, "UL1", moved["position"], day),
            (3, "", "UL1", day),
        ]
        conn.execute(text("update child_managers set ends_at=now() where child_id=:k"), {"k": kid})
    post(client, user, url, first, 409)
    post(
        client,
        user,
        url,
        first | {"requestId": str(uuid4()), "revision": 3, "position": "UR4"},
        409,
    )
    assert not client.get("/v1/growth", headers=bearer(user)).json()["items"]


def test_reading_activity(client, engine):
    other, user, *_ = setup_join(client, engine, 7218)

    def card():
        return client.get("/v1/growth", headers=bearer(user)).json()["items"][0]

    url = "/v1/growth/reading"
    body = {"ticket": card()["ticket"], "requestId": str(uuid4()), "quote": "小熊在找家"}
    assert not card()["entries"]
    with ThreadPoolExecutor(2) as pool:
        list(pool.map(lambda _: post(client, user, url, body), range(2)))
    post(client, other, url, body, 409)
    post(client, user, url, body | {"quote": "替换"}, 409)
    for invalid in ("长" * 41, "一\n二"):
        post(client, user, url, body | {"quote": invalid}, 422)
    (entry,) = card()["entries"]
    assert entry["activity"] == "read" and entry["recorder"] == "我"
    assert entry["fact"] == "亲子共读 · 猜猜下一页 · 孩子说「小熊在找家」"
    post(client, user, url, {"ticket": body["ticket"], "requestId": str(uuid4())})
    assert card()["entries"][0]["fact"] == "亲子共读 · 猜猜下一页"


def test_tooth_change(client, engine):
    other, user, _, kid, _ = setup_join(client, engine, 7239)

    def card(who=user):
        return client.get("/v1/growth", headers=bearer(who)).json()["items"][0]

    url = "/v1/growth/tooth"
    first = {
        "ticket": card()["ticket"],
        "requestId": str(uuid4()),
        "revision": 0,
        "source": "",
        "position": "UL1",
        "day": "2020-01-01",
    }
    post(client, user, url, first)
    loss = first | {
        "source": "UL1",
        "revision": 1,
        "event": "loss",
        "requestId": str(uuid4()),
        "day": "2025-02-01",
    }
    for bad in [{"event": "permanent"}, {"position": "UL2"}, {"source": ""}, {"day": "2019-12-31"}]:
        post(client, user, url, loss | bad, 409)
    for bad in [{"event": "unknown"}, {"day": "2025-02-29"}, {"day": "2099-01-01"}]:
        post(client, user, url, loss | bad, 422)
    post(client, other, url, loss, 409)
    assert not card(other)["toothHistory"]

    def send(body):
        return client.post(url, json=body, headers=bearer(user)).status_code

    attempts = [loss, loss | {"requestId": str(uuid4()), "day": "2025-02-02"}]
    with ThreadPoolExecutor(2) as pool:
        codes = list(pool.map(send, attempts))
    assert sorted(codes) == [200, 409]
    loss = attempts[codes.index(200)]
    before = card()["toothHistory"]
    assert [e["event"] for e in before] == ["milk", "loss"]
    assert all(e["recorder"] for e in before)
    new = loss | {
        "requestId": str(uuid4()),
        "revision": 2,
        "event": "permanent",
        "day": "2025-03-01",
    }
    for bad in [{"event": "loss"}, {"event": ""}, {"day": "2025-01-31"}, {"position": "UR2"}]:
        post(client, user, url, new | bad, 409)
    post(client, user, url, new)
    post(client, user, url, loss)
    post(client, user, url, new)
    post(client, user, url, new | {"day": "2025-03-02"}, 409)
    post(client, user, url, new | {"revision": 3, "requestId": str(uuid4())}, 409)
    final = card()
    assert final["toothHistory"][:-1] == before
    assert final["toothHistory"][-1]["event"] == "permanent"
    assert final["teeth"] == [{"position": "UL1", "day": first["day"]}]
    with engine.begin() as conn:
        conn.execute(text("update child_managers set ends_at=now() where child_id=:k"), {"k": kid})
    post(client, user, url, new, 409)
    assert not client.get("/v1/growth", headers=bearer(user)).json()["items"]


def test_upgrade_teeth(client, engine):
    cfg = Config("alembic.ini")
    with engine.begin() as conn:
        cfg.attributes["connection"] = conn
        command.downgrade(cfg, "0109")
    _, user, _, kid, _ = setup_join(client, engine, 7239)
    with engine.begin() as conn:
        ref, actor = conn.execute(
            text("""select m.member_ref,c.account_id from memberships m
            join child_managers c on c.child_id=m.person_id where c.child_id=:kid"""),
            {"kid": kid},
        ).one()
        for rev, (source, position, day) in enumerate(
            [("", "UL1", "2019-01-01"), ("UL1", "UL2", "2019-02-01"), ("", "UL1", "2019-03-01")], 1
        ):
            conn.execute(
                text("""insert into tooth_changes(member_ref,revision,author,operation,source,position,day)
                values(:ref,:rev,:actor,:op,:source,:position,:day)"""),
                {
                    "ref": ref,
                    "rev": rev,
                    "actor": actor,
                    "op": uuid4(),
                    "source": source,
                    "position": position,
                    "day": day,
                },
            )
        cfg.attributes["connection"] = conn
        command.upgrade(cfg, "head")

    def card():
        return client.get("/v1/growth", headers=bearer(user)).json()["items"][0]

    old = card()["toothHistory"]
    assert [(e["currentPosition"], e["position"], e["day"], e["recorder"]) for e in old] == [
        ("UL2", "UL1", "2019-01-01", "我"),
        ("UL2", "UL2", "2019-02-01", "我"),
        ("UL1", "UL1", "2019-03-01", "我"),
    ]
    for rev, event in enumerate(["loss", "permanent"], 3):
        post(
            client,
            user,
            "/v1/growth/tooth",
            {
                "ticket": card()["ticket"],
                "requestId": str(uuid4()),
                "source": "UL2",
                "position": "UL2",
                "event": event,
                "revision": rev,
                "day": "2025-01-01",
            },
        )
        facts = card()["toothHistory"]
        assert facts[:2] == old[:2] and facts[-1] == old[-1] and facts[-2]["event"] == event
    with pytest.raises(RuntimeError, match="换牙"), engine.begin() as conn:
        cfg.attributes["connection"] = conn
        command.downgrade(cfg, "0109")
    assert card()["toothHistory"] == facts
