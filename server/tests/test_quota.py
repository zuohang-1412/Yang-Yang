from sqlalchemy.orm import Session

from yangyang.identity.models import Account, Person
from yangyang.identity.quota import personal_grants


def test_only_active_accounts_receive_personal_space(engine):
    with Session(engine) as db:
        a, b = Account(public_id="YY0000000086"), Account(public_id="YY0000000087")
        db.add_all([a, b])
        db.flush()
        adult = Person(nickname="禾", account_id=a.account_id)
        peer = Person(nickname="禾", account_id=b.account_id)
        child = Person(nickname="禾")
        db.add_all([adult, peer, child])
        db.flush()
        assert not personal_grants(db, {child.person_id})
        first = personal_grants(db, {adult.person_id, child.person_id})
        second = personal_grants(db, {adult.person_id, peer.person_id})
        assert first == {a.account_id: 5}
        assert first | second == {a.account_id: 5, b.account_id: 5}
        b.active = False
        assert personal_grants(db, {peer.person_id}) == {}


def test_quota_cannot_target_another_account(client):
    from .support import bearer
    from .test_invitations import register

    url = "/v1/me/quota"
    assert client.get(url).status_code == 401
    a, b = register(client, 8681), register(client, 8682)
    for user, other in [(a, b), (b, a)]:
        result = client.get(
            url, headers=bearer(user), params={"owner": other["profile"]["yangyangId"]}
        )
        assert result.json() == {"owner": user["profile"]["yangyangId"], "freeGb": 5}


def test_cloud_race_and_export(client):
    from concurrent.futures import ThreadPoolExecutor

    from .support import bearer, credentials
    from .test_invitations import register

    a = register(client, 8791)
    b = client.post("/v1/sessions", json=credentials(8791) | {"device": "android"}).json()
    other = register(client, 8792)
    url = "/v1/me/quota/"

    def post(user, n, content=None):
        payload = {"sample": n}
        if content is not None:
            payload["content"] = content
        return client.post(
            url + ("export" if content is None else "samples"), headers=bearer(user), json=payload
        )

    content = "春" * 1333 + "!"
    first = post(a, 91, content).json()
    assert first["usedBytes"] == 4000 and first["checkSpace"] and not first["migrateFiles"]
    assert post(b, 91).status_code == post(b, 92, "x").status_code == 409
    devices = "/v1/devices"
    here = client.get(devices, headers=bearer(b)).json()["here"]
    proof = {"password": credentials(8791)["password"]}
    assert (
        client.post(
            devices, headers=bearer(a), json=proof | {"code": here["code"], "recover": False}
        ).status_code
        == 200
    )
    assert not post(b, 91, content).json()["checkSpace"]
    assert post(b, 91, "changed").status_code == 409
    with ThreadPoolExecutor(2) as pool:
        retries = [r.json() for r in pool.map(post, [a, b], [92, 92], ["b" * 750] * 2)]
    assert sum(r["created"] for r in retries) == 1
    assert sum(r["migrateFiles"] for r in retries) == 1
    assert all(r["accepted"] and r["usedBytes"] == 4750 and not r["checkSpace"] for r in retries)
    assert not post(a, 92, "b" * 750).json()["migrateFiles"]
    with ThreadPoolExecutor(2) as pool:
        rows = [r.json() for r in pool.map(post, [a, b], [93, 94], ["c" * 250, "d" * 250])]
    assert sum(r["accepted"] for r in rows) == 1
    assert all(r["usedBytes"] == 5000 for r in rows)
    assert post(a, 91, content).json()["accepted"]
    assert post(other, 91).status_code == 404
    assert post(b, 91).json()["content"] == content
    assert post(a, 93 + int(rows[0]["accepted"])).status_code == 404
    assert client.post(url + "export", json={"sample": 91}).status_code == 401
    assert (
        client.post(
            devices + "/revoke", headers=bearer(a), json=proof | {"sessionId": here["sessionId"]}
        ).status_code
        == 200
    )
    assert post(b, 91).status_code == post(b, 95, "x").status_code == 401
