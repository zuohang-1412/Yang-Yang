from concurrent.futures import ThreadPoolExecutor
from uuid import uuid4

from .test_invitations import register
from .test_parent_invitations import home, post, public, setup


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
    send("check", key, b, 409)
    send("check", dict(key, actor=public(x)), x, 409)
    assert not send("access", dict(key, actor=public(b), enabled=True, version=0), b)["items"]
    assert not send("access", dict(key, enabled=False, version=1))["items"]
    send("intake", body, a, 409)
    assert not send("check", key)["items"]
    assert len(send("access", dict(key, enabled=True, version=2))["items"]) == 2
    send("intake", body, a, 409)

    # 家庭名单变化时旧授权即使还在同一会话也不得再读。
    from sqlalchemy import text

    with engine.begin() as connection:
        connection.execute(
            text("UPDATE families SET roster_version=roster_version+1 WHERE family_id=:id"),
            {"id": key["family"]},
        )
    send("check", key, a, 409)
    updated = dict(key, roster=key["roster"] + 1)
    assert send("check", updated) == {"version": 3, "enabled": False, "items": []}
    send("intake", dict(body, version=3, roster=updated["roster"]), a, 409)
    send("check", dict(key, family=str(uuid4())), a, 409)
