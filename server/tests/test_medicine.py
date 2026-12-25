from concurrent.futures import ThreadPoolExecutor
from datetime import UTC, datetime
from uuid import uuid4

import pytest
from alembic import command
from alembic.config import Config
from sqlalchemy import text

from .conftest import isolated_database
from .support import bearer, credentials
from .test_care_grants import items
from .test_feeding import target
from .test_invitations import register
from .test_parent_invitations import home, post, public, setup


@pytest.fixture(scope="module")
def engine():
    with isolated_database() as db:
        yield db


def test_cabinet(client, engine):
    a, b, _ = setup(client, engine, 9540, combined=False)
    x = register(client, 9544)
    h = home(client, a)
    key = {"family": h["familyId"], "actor": public(a), "roster": h["rosterVersion"]}
    url = "/v1/medicine/"

    def send(action, data, user=a, status=200):
        return post(client, user, url + action, data, status)

    assert not send("check", key)["enabled"]
    batch = {
        "name": "虚构样本",
        "specification": "10毫升",
        "lot": "A",
        "location": "一层",
        "unit": "毫升",
        "thousandths": 1234,
        "expiry": "",
        "request": str(uuid4()),
    }
    body = dict(key, version=1, batch=batch)
    send("intake", body, a, 409)
    send("access", dict(key, enabled=True, version=0))
    with ThreadPoolExecutor(2) as pool:
        for result in pool.map(lambda _: send("intake", body), range(2)):
            assert result["items"] == [batch]
    send("intake", dict(body, batch=dict(batch, lot="B")), a, 409)
    send("intake", dict(body, batch=dict(batch, unit="片")), a, 422)
    send("intake", dict(body, batch=dict(batch, expiry="2027-02-29")), a, 422)
    second = dict(batch, lot="B", request=str(uuid4()), expiry="2028-02-29")
    assert len(send("intake", dict(body, batch=second))["items"]) == 2
    out = dict(
        key,
        version=1,
        request=str(uuid4()),
        batch=batch["request"],
        unit="毫升",
        amount=1,
        before=1234,
    )
    send("outbound", dict(out, amount=1235), a, 409)
    send("outbound", dict(out, amount=0), a, 422)
    send("outbound", dict(out, unit="克"), a, 409)
    with ThreadPoolExecutor(2) as pool:
        for result in pool.map(lambda _: send("outbound", out), range(2)):
            assert {i["lot"]: i["thousandths"] for i in result["items"]} == {"A": 1233, "B": 1234}
    send("outbound", dict(out, amount=2), a, 409)

    def race(_):
        return client.post(
            url + "outbound",
            headers=bearer(a),
            json=dict(out, request=str(uuid4()), before=1233, amount=1233),
        ).status_code

    with ThreadPoolExecutor(2) as pool:
        assert sorted(pool.map(race, range(2))) == [200, 409]
    assert {i["lot"]: i["thousandths"] for i in send("outbound", out)["items"]} == {
        "A": 0,
        "B": 1234,
    }
    login = credentials(9540) | {"device": "android"}
    new = client.post("/v1/sessions", json=login).json()
    send("check", key, new, 409)
    code = client.get("/v1/devices", headers=bearer(new)).json()["here"]["code"]
    post(client, a, "/v1/devices", {"code": code, "password": login["password"], "recover": False})
    assert not send("check", key, new)["items"]
    assert (
        send("access", dict(key, enabled=True, version=0), new)["items"]
        == send("check", key)["items"]
    )
    box = dict(batch, unit="盒", request=str(uuid4()), thousandths=2000, lot="C")
    send("intake", dict(body, batch=box))
    take = dict(out, batch=box["request"], unit="盒", before=2000, request=str(uuid4()))
    send("outbound", take, new, 422)
    take["amount"] = 1000
    send("outbound", take, new)
    # 数量仍够，但另一会话看到的是旧余量，须再次核对。
    send("outbound", dict(take, request=str(uuid4())), a, 409)
    assert {i["lot"]: i["thousandths"] for i in send("check", key)["items"]} == {
        "A": 0,
        "B": 1234,
        "C": 1000,
    }
    scope = {"target": target(items(client, a, "/v1/managed-children")[0])}
    assert not post(client, a, "/v1/medication-history", scope)["items"]
    with pytest.raises(RuntimeError, match="已有出库流水"), engine.begin() as conn:
        cfg = Config("alembic.ini")
        cfg.attributes["connection"] = conn
        command.downgrade(cfg, "0088")
    send("check", key, b, 409)
    send("check", dict(key, actor=public(x)), x, 409)
    assert not send("access", dict(key, actor=public(b), enabled=True, version=0), b)["items"]
    send("outbound", dict(out, actor=public(b)), b, 409)
    # 模拟原成人账号被识别为已绑定儿童，旧会话不能继续使用药箱。
    with engine.begin() as conn:
        conn.execute(
            text("""insert into child_origins(child_id,created_by)
            select p.person_id,creator.account_id from people p
            join accounts holder using(account_id)
            cross join accounts creator where holder.public_id=:b and creator.public_id=:a"""),
            {"b": public(b), "a": public(a)},
        )
    send("check", dict(key, actor=public(b)), b, 409)
    send("access", dict(key, actor=public(b), version=1, enabled=True), b, 409)
    assert not send("access", dict(key, enabled=False, version=1))["items"]
    send("intake", body, a, 409)
    send("outbound", out, a, 409)
    assert not send("check", key)["items"]
    assert len(send("access", dict(key, enabled=True, version=2))["items"]) == 3
    send("intake", body, a, 409)

    send("outbound", take, a, 409)
    # 同一账号在另一家庭是普通成员，独立授权后也没有原家庭的批次。
    other = uuid4()
    with engine.begin() as connection:
        roster = connection.scalar(
            text(
                "INSERT INTO families(family_id,name) VALUES (:id,'另一家') RETURNING roster_version"
            ),
            {"id": other},
        )
        connection.execute(
            text("""
                INSERT INTO memberships(family_id,person_id,manages_roster)
                SELECT :id,person_id,false FROM memberships WHERE family_id=:old
            """),
            {"id": other, "old": key["family"]},
        )
    alternate = dict(key, family=str(other), roster=roster)
    assert not send("check", alternate)["enabled"]
    assert not send("access", dict(alternate, enabled=True, version=0))["items"]
    assert len(send("check", key)["items"]) == 3

    send("outbound", dict(out, **alternate), a, 409)

    def change(enabled):
        return client.post(
            url + "access", headers=bearer(a), json=dict(alternate, enabled=enabled, version=1)
        ).status_code

    with ThreadPoolExecutor(2) as pool:
        assert sorted(pool.map(change, [True, False])) == [200, 409]
    assert send("check", alternate)["version"] == 2

    # 家庭名单变化时旧授权即使还在同一会话也不得再读。
    with engine.begin() as connection:
        connection.execute(
            text("UPDATE families SET roster_version=roster_version+1 WHERE family_id=:id"),
            {"id": key["family"]},
        )
    send("outbound", dict(out, version=3), a, 409)
    send("check", key, a, 409)
    updated = dict(key, roster=key["roster"] + 1)
    stale = send("check", updated)
    assert stale["version"] == 3 and not stale["enabled"]
    assert not stale["items"] and not stale["received"] and not stale["sent"]
    send("intake", dict(body, version=3, roster=updated["roster"]), a, 409)
    send("check", dict(key, family=str(uuid4())), a, 409)

    with engine.begin() as connection:
        connection.execute(
            text("""UPDATE device_sessions SET trusted=false
                 WHERE account_id=(SELECT account_id FROM accounts WHERE public_id=:actor)"""),
            {"actor": public(a)},
        )
    send("check", alternate, a, 409)


def test_batch_reader(client, engine):
    a, b, _ = setup(client, engine, 9580, combined=False)
    h = home(client, a)
    url = "/v1/medicine/"

    def key(user):
        return {"family": h["familyId"], "actor": public(user), "roster": h["rosterVersion"]}

    def call(user, endpoint="views", status=200, **data):
        return post(client, user, url + endpoint, key(user) | data, status)

    def shopping(user):
        return client.get("/v1/assignments", headers=bearer(user)).json()

    post(
        client,
        a,
        "/v1/assignments",
        {
            "todo": str(uuid4()),
            "recipient": shopping(a)["people"][0]["ref"],
            "title": "采购 · 纸巾 × 3 包",
            "planned": 3,
        },
    )
    supplies = shopping(b)
    assert supplies["items"][0]["planned"] == 3
    scope = {"target": target(items(client, a, "/v1/managed-children")[0])}
    post(
        client,
        a,
        "/v1/medication-share",
        {
            **scope,
            "id": str(uuid4()),
            "occurred": datetime.now(UTC).isoformat(),
            "confirmed": datetime.now(UTC).isoformat(),
            "name": "虚构个人用药",
        },
    )
    code = call(b)["code"]
    call(a, "access", version=0, enabled=True)
    batch = {
        "request": str(uuid4()),
        "name": "虚构同名",
        "lot": "甲",
        "location": "上层",
        "specification": "5克",
        "expiry": "2029-05-11",
        "unit": "盒",
        "thousandths": 3000,
    }
    other = dict(batch, request=str(uuid4()), lot="乙", location="私密位置")
    for item in [batch, other]:
        call(a, "intake", version=1, batch=item)
    assert not call(b)["received"]
    assert shopping(b) == supplies
    grant = {
        "version": 1,
        "sourceCode": call(a)["code"],
        "batch": batch["request"],
        "recipient": public(b),
        "code": code,
    }
    call(a, "allow", 409, **(grant | {"code": call(a)["code"]}))
    call(a, "allow", 409, **(grant | {"batch": str(uuid4())}))
    call(b, "allow", 409, **grant)

    def race(_):
        return client.post(url + "allow", headers=bearer(a), json=key(a) | grant).status_code

    with ThreadPoolExecutor(2) as pool:
        assert sorted(pool.map(race, range(2))) == [200, 409]
    (sent,) = call(a)["sent"]
    assert sent["batch"] == batch["request"] and sent["code"] == code
    ref = sent["ref"]
    assert not call(b, "check")["received"]
    result = call(b)
    assert not result["enabled"] and not result["items"] and not result["sent"]
    assert result["received"] == [{"sender": public(a), "item": dict(batch, request=ref)}]
    assert shopping(b) == supplies
    post(client, b, "/v1/medication-history", scope, 404)
    assert "虚构个人用药" not in str(result)
    call(b, "views", 422, batch=other["request"])
    call(b, "views", 422, owner=public(a))
    call(b, "views", 409, family=str(uuid4()))
    call(b, "check", 422, batch=other["request"])
    call(b, "check", 409, actor=public(a))
    call(b, "access", enabled=True, version=0)
    for guessed in (batch["request"], ref, other["request"]):
        call(
            b,
            "link",
            409,
            version=1,
            target="self",
            record=str(uuid4()),
            action="new",
            revision=0,
            request=str(uuid4()),
            batch=guessed,
            unit="盒",
            amount=1000,
            before=3000,
        )
        call(
            b,
            "outbound",
            409,
            version=1,
            request=str(uuid4()),
            batch=guessed,
            unit="盒",
            amount=1000,
            before=3000,
        )
        call(
            b,
            "allow",
            409,
            version=1,
            sourceCode=code,
            batch=guessed,
            recipient=public(a),
            code=call(a)["code"],
        )
    call(b, "withdraw", 409, ref=ref, version=1)
    call(
        a,
        "outbound",
        version=2,
        request=str(uuid4()),
        batch=batch["request"],
        unit="盒",
        amount=1000,
        before=3000,
    )
    assert call(b)["received"][0]["item"] == dict(batch, request=ref, thousandths=2000)
    login = credentials(9581) | {"device": "android"}
    new = client.post("/v1/sessions", json=login).json()
    pair_code = client.get("/v1/devices", headers=bearer(new)).json()["here"]["code"]
    post(
        client,
        b,
        "/v1/devices",
        {"code": pair_code, "password": login["password"], "recover": False},
    )
    assert not call(new)["received"] and call(new)["code"] != code
    with pytest.raises(RuntimeError, match="仍有药箱授权"), engine.begin() as conn:
        cfg = Config("alembic.ini")
        cfg.attributes["connection"] = conn
        command.downgrade(cfg, "0089")
    call(a, "withdraw", version=2, ref=ref)
    assert not call(b)["received"]
    call(a, "allow", 409, **grant)
    call(a, "withdraw", 409, version=2, ref=ref)
    call(a, "allow", **(grant | {"version": 3}))
    call(a, "withdraw", 409, version=4, ref=ref)
    assert call(b)["received"]
    call(a, "access", enabled=False, version=4)
    assert not call(b)["received"]
    assert not call(a, "access", enabled=True, version=5)["sent"]
    call(a, "allow", **(grant | {"version": 6}))
    with engine.begin() as conn:
        conn.execute(
            text("""INSERT INTO child_origins(child_id,created_by)
            SELECT p.person_id,creator.account_id FROM people p
            JOIN accounts holder USING(account_id)
            CROSS JOIN accounts creator WHERE holder.public_id=:b AND creator.public_id=:a"""),
            {"b": public(b), "a": public(a)},
        )
    call(b, "views", 409)
    with engine.begin() as conn:
        conn.execute(
            text("""DELETE FROM child_origins WHERE child_id=(
            SELECT person_id FROM people JOIN accounts USING(account_id) WHERE public_id=:b)"""),
            {"b": public(b)},
        )
        conn.execute(
            text("UPDATE families SET roster_version=roster_version+1 WHERE family_id=:id"),
            {"id": h["familyId"]},
        )
    call(b, "views", 409)
    h["rosterVersion"] += 1
    assert not call(b)["received"]
    assert not call(a, "access", version=7, enabled=True)["sent"]
    call(a, "allow", **(grant | {"version": 8}))
    assert len(call(b)["received"]) == 1
    with engine.begin() as conn:
        conn.execute(
            text("""UPDATE device_sessions SET trusted=false
            WHERE account_id=(SELECT account_id FROM accounts WHERE public_id=:actor)"""),
            {"actor": public(a)},
        )
    assert not call(b)["received"]


def test_view_scope_and_device_revocation(client, engine):
    a, b, _ = setup(client, engine, 9590, combined=False)
    family = home(client, a)
    original = {"family": family["familyId"], "roster": family["rosterVersion"]}
    # 同两个成人也在另一家庭，有效成员身份不能跨家复用。
    with engine.begin() as conn:
        second = uuid4()
        roster = conn.scalar(
            text(
                "INSERT INTO families(family_id,name) VALUES (:id,'另一家') RETURNING roster_version"
            ),
            {"id": second},
        )
        conn.execute(
            text("""INSERT INTO memberships(family_id,person_id,manages_roster)
        SELECT :id,person_id,false FROM memberships WHERE family_id=:old"""),
            {"id": second, "old": original["family"]},
        )
    other = {"family": str(second), "roster": roster}

    def call(user, action="views", status=200, home_key=original, **data):
        return post(
            client,
            user,
            "/v1/medicine/" + action,
            home_key | {"actor": public(user)} | data,
            status,
        )

    def here(user):
        return client.get("/v1/devices", headers=bearer(user)).json()["here"]

    def trusted(user, number):
        login = credentials(number) | {"device": "android"}
        new = client.post("/v1/sessions", json=login).json()
        post(
            client,
            user,
            "/v1/devices",
            {"code": here(new)["code"], "password": login["password"], "recover": False},
        )
        return new

    a2, b2 = trusted(a, 9590), trusted(b, 9591)
    for user in (a, a2):
        call(user, "access", version=0, enabled=True)
    batch = {
        "request": str(uuid4()),
        "name": "虚构包装",
        "lot": "同批",
        "location": "内层",
        "specification": "5片",
        "unit": "盒",
        "thousandths": 1000,
        "expiry": "",
    }
    call(a, "intake", version=1, batch=batch)
    grant = {
        "version": 1,
        "batch": batch["request"],
        "recipient": public(b),
        "code": call(b)["code"],
        "sourceCode": call(a)["code"],
    }
    alternate = call(b, home_key=other)
    assert alternate["code"] != grant["code"]
    call(a, "allow", 409, **(grant | {"code": alternate["code"]}))
    (sent,) = call(a, "allow", **grant)["sent"]
    assert call(b)["received"]
    assert not call(b, home_key=other)["received"]
    assert not call(b2)["received"]
    call(a, "withdraw", ref=sent["ref"], version=2)
    call(a2, "allow", 409, **grant)
    assert not call(b)["received"]
    call(a, "allow", **(grant | {"version": 3}))
    post(
        client,
        b2,
        "/v1/devices/revoke",
        {"password": credentials(9591)["password"], "sessionId": here(b)["sessionId"]},
    )
    call(b, "views", 401)
    assert not call(b2)["received"] and not call(a)["sent"]
    call(a, "allow", 409, **(grant | {"version": 4}))
    call(a, "allow", **(grant | {"version": 4, "code": call(b2)["code"]}))
    assert call(b2)["received"]
    post(
        client,
        a2,
        "/v1/devices/revoke",
        {"password": credentials(9590)["password"], "sessionId": here(a)["sessionId"]},
    )
    assert not call(b2)["received"] and not call(a2)["sent"]


def test_link(client, engine):
    a, b, _ = setup(client, engine, 9710, combined=False)
    h = home(client, a)
    key = {"family": h["familyId"], "actor": public(a), "roster": h["rosterVersion"]}

    def send(action, data, status=200, user=a):
        return post(client, user, "/v1/medicine/" + action, data, status)

    send("access", dict(key, version=0, enabled=True))
    batches = []
    for lot in "AB":
        batch = {
            "name": "同名",
            "specification": "虚构",
            "location": "上",
            "lot": lot,
            "unit": "片",
            "expiry": "",
            "thousandths": 3000,
            "request": str(uuid4()),
        }
        send("intake", dict(key, version=1, batch=batch))
        batches.append(batch["request"])
    scope = dict(key, version=1, record=str(uuid4()), target="self")
    out = dict(
        scope,
        request=str(uuid4()),
        amount=1000,
        batch=batches[1],
        unit="片",
        before=3000,
        action="new",
        revision=0,
    )
    assert not send("links", scope)["events"]
    send("link", dict(out, amount=4000), 409)
    send("link", dict(out, unit="克"), 409)
    send("link", out, 409, b)
    peer = dict(key, actor=public(b))
    send("access", dict(peer, enabled=True, version=0), 200, b)
    send("link", dict(out, **peer), 409, b)
    send("link", dict(out, family=str(uuid4())), 409)
    with ThreadPoolExecutor(2) as pool:
        results = list(pool.map(lambda _: send("link", out), range(2)))
    assert results[0] == results[1]
    assert {i["lot"]: i["thousandths"] for i in results[0]["items"]} == {"A": 3000, "B": 2000}
    send("link", dict(out, request=str(uuid4()), before=2000), 409)
    send("link", dict(out, action="reuse", record=str(uuid4())), 409)
    send("links", dict(scope, **peer), 409, b)
    send("link", dict(out, **peer, action="reuse"), 409, b)
    released = send("link", dict(out, action="detach", revision=1))
    assert len(released["events"]) == 2
    send("link", out, 409)
    send("link", dict(out, revision=2, request=str(uuid4()), before=2000), 409)
    restored = send("link", dict(out, revision=2, action="reuse"))
    assert restored["items"] == results[0]["items"]
    assert send("links", scope) == restored
    second = dict(out, request=str(uuid4()), before=2000)
    send(
        "outbound",
        {k: v for k, v in second.items() if k not in {"action", "revision", "record", "target"}},
    )
    send("link", dict(out, action="detach", revision=3))
    changed = send("link", dict(second, action="reuse", revision=4))
    assert [r["before"] for r in changed["receipts"]] == [3000, 2000]
    assert next(i["thousandths"] for i in changed["items"] if i["lot"] == "B") == 1000
    kid = target(items(client, a, "/v1/managed-children")[0])
    child = dict(out, action="reuse", target=kid, record=str(uuid4()))
    send("link", dict(child, request=second["request"], before=2000), 409)
    send("link", child)
    send("link", dict(child, target="self"), 409)
    with engine.begin() as c:
        c.execute(
            text(
                "update child_managers set ends_at=clock_timestamp() where child_id=(select person_id from memberships where member_ref=:ref)"
            ),
            {"ref": kid.split("/")[1]},
        )
    send("link", dict(child, action="detach", revision=1), 404)
    send("link", dict(child, record=str(uuid4())), 404)
    with pytest.raises(RuntimeError, match="仍有用药关联流水"), engine.begin() as c:
        cfg = Config("alembic.ini")
        cfg.attributes["connection"] = c
        command.downgrade(cfg, "0090")
    send("access", dict(key, version=1, enabled=False))
    send("links", scope, 409)
    send("link", out, 409)
