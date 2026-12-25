from concurrent.futures import ThreadPoolExecutor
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
    assert send("check", updated) == {"version": 3, "enabled": False, "items": []}
    send("intake", dict(body, version=3, roster=updated["roster"]), a, 409)
    send("check", dict(key, family=str(uuid4())), a, 409)

    with engine.begin() as connection:
        connection.execute(
            text("""UPDATE device_sessions SET trusted=false
                 WHERE account_id=(SELECT account_id FROM accounts WHERE public_id=:actor)"""),
            {"actor": public(a)},
        )
    send("check", alternate, a, 409)
