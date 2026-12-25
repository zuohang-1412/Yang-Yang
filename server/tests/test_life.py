from uuid import uuid4

from .support import bearer
from .test_invitations import register
from .test_parent_invitations import home, post, public, setup


def test_life(client, engine):
    a, b, _ = setup(client, engine, 9620, combined=False)
    x = register(client, 9624)
    h = home(client, a)
    url = "/v1/life"

    def board(user):
        return client.get(url, headers=bearer(user)).json()["items"]

    body = {
        "author": public(a),
        "family": h["familyId"],
        "rosterVersion": h["rosterVersion"],
        "record": str(uuid4()),
        "version": 0,
        "readers": [{"publicId": public(b)}],
        "content": "虚构风筝",
    }
    check = {k: v for k, v in body.items() if k != "content"}

    def grants():
        return client.get(url + "/grants", headers=bearer(a)).json()["items"]

    assert any(g["publicId"] == public(b) and g["canSend"] for g in grants())
    assert post(client, a, url + "/check", check) == check
    post(client, a, url + "/check", body, 422)
    post(client, x, url + "/check", check, 409)
    assert board(b) == []
    post(client, x, url, body, 409)
    post(client, a, url, dict(body, rosterVersion=0), 409)
    post(client, a, url, dict(body, readers=body["readers"] + [{"publicId": public(x)}]), 409)
    post(client, a, url, dict(body, original="原件"), 422)
    assert board(b) == []
    for _ in range(2):
        post(client, a, url, body)
    assert board(b) == [] and board(a) == []

    def choice(user):
        return client.get(url, headers=bearer(user)).json()["scopes"][0]

    grant = dict(choice(b), enabled=True)
    change = url + "/scope"
    post(client, a, change, grant, 409)
    post(client, b, change, dict(grant, family=str(uuid4())), 409)
    post(client, b, change, dict(grant, session=str(uuid4())), 409)
    receipt = post(client, b, change, grant)
    assert post(client, b, change, grant) == receipt
    assert board(b) == []
    post(client, a, url, dict(body, version=1))
    assert board(b) == []
    body["record"] = str(uuid4())
    post(client, a, url, body)
    assert post(client, b, change, grant) == receipt
    assert len(board(b)) == 1 and board(b)[0]["content"] == "虚构风筝"
    assert board(b)[0]["family"] == h["familyId"]
    post(client, a, url, body)
    post(client, a, url, dict(body, content="同版本的其他文字"), 409)
    assert [item["content"] for item in board(b)] == ["虚构风筝"]
    assert board(x) == [] and home(client, a) == h

    def memories():
        return client.get("/v1/timeline", headers=bearer(b)).json()["items"]

    assert [m["title"] for m in memories()] == ["虚构风筝"]

    def shares(user):
        return client.get(url, headers=bearer(user)).json().get("shares", [])

    assert {"record": body["record"], "stopped": False} in shares(a)
    assert not shares(b) and not shares(x)
    stop = {"author": public(a), "record": body["record"]}
    post(client, x, url + "/stop", stop, 409)
    for _ in range(2):
        post(client, a, url + "/stop", stop)
    assert board(b) == [] and board(a) == []
    assert not memories()
    assert {"record": body["record"], "stopped": True, "shareGeneration": 1} in shares(a)
    assert {"record": body["record"], "stopped": False} not in shares(a)
    assert not shares(b) and not shares(x)
    post(client, a, url + "/check", dict(check, record=body["record"]), 409)
    post(client, a, url, body, 409)
    post(client, a, url, dict(body, version=10), 409)
    body["record"] = str(uuid4())
    post(client, a, url, body)
    assert len(board(b)) == 1
    post(client, b, change, dict(receipt, enabled=False))
    assert board(b) == []
    post(client, b, change, grant, 409)
    post(client, b, change, dict(choice(b), enabled=True))
    assert board(b) == []
    post(client, a, url, dict(body, record=str(uuid4())))
    assert len(board(b)) == 1
    check["record"] = body["record"]
    post(client, a, url + "/check", check)
    post(
        client,
        a,
        "/v1/partnership",
        {"familyId": h["familyId"], "rosterVersion": h["rosterVersion"], "action": "stop"},
    )
    assert board(b) == []
    assert not any(g["canSend"] for g in grants() if g["publicId"] == public(b))
    post(client, a, url, body, 409)
    post(client, a, url + "/check", check, 409)
    post(client, a, url, dict(body, rosterVersion=home(client, a)["rosterVersion"]), 409)


def test_stop_racing_upload(client, engine):
    from concurrent.futures import ThreadPoolExecutor

    a, b, _ = setup(client, engine, 9630, combined=False)
    h = home(client, a)
    key = {"author": public(a), "record": str(uuid4())}
    body = {
        **key,
        "family": h["familyId"],
        "rosterVersion": h["rosterVersion"],
        "version": 0,
        "readers": [{"publicId": public(b)}],
        "content": "虚构晚霞",
    }
    with ThreadPoolExecutor(2) as pool:
        upload = pool.submit(client.post, "/v1/life", headers=bearer(a), json=body)
        stop = pool.submit(post, client, a, "/v1/life/stop", key)
        assert upload.result().status_code in (200, 409)
        assert stop.result()["record"] == key["record"]
    assert client.get("/v1/life", headers=bearer(b)).json()["items"] == []
    post(client, a, "/v1/life", body, 409)


def test_trusted_sessions_and_two_homes(client, engine):
    from sqlalchemy import text

    from .support import credentials
    from .test_child_registration import pair

    a, b, h = pair(client, 9740)
    _, _, other = pair(client, 9742)
    with engine.begin() as c:
        ref = c.scalar(
            text("""insert into memberships(family_id,person_id,manages_roster)
            select :family,p.person_id,false from people p join accounts a using(account_id)
            where a.public_id=:who returning member_ref"""),
            {"family": other["familyId"], "who": public(b)},
        )
    login = credentials(9741)
    new = client.post("/v1/sessions", json=login | {"device": "ios"}).json()
    url = "/v1/life"
    change = url + "/scope"

    def board(user):
        return client.get(url, headers=bearer(user)).json()

    def enable(user):
        choices = board(user)["scopes"]
        assert len(choices) == 2
        return next(s for s in choices if s["family"] == h["familyId"]) | {"enabled": True}

    old = enable(b)
    first = post(client, b, change, old)
    devices = "/v1/devices"
    code = client.get(devices, headers=bearer(new)).json()["here"]["code"]
    check = {
        "author": public(b),
        "family": h["familyId"],
        "rosterVersion": h["rosterVersion"],
        "record": str(uuid4()),
        "version": 0,
        "readers": [{"publicId": public(a)}],
    }

    def partner():
        rows = client.get(url + "/grants", headers=bearer(new)).json()["items"]
        return next(g for g in rows if g["publicId"] == public(a))

    assert not partner()["canSend"]
    post(client, new, url + "/check", check, 409)
    post(client, new, change, old, 409)
    post(client, b, devices, {"code": code, "password": login["password"], "recover": False})
    post(client, new, change, old, 409)

    assert partner()["canSend"]
    post(client, new, url + "/check", check)

    def send():
        post(
            client,
            a,
            url,
            {
                "author": public(a),
                "family": h["familyId"],
                "rosterVersion": h["rosterVersion"],
                "record": str(uuid4()),
                "version": 0,
                "readers": [{"publicId": public(b)}],
                "content": "虚构纸船",
            },
        )

    send()
    assert len(board(b)["items"]) == 1 and not board(new)["items"]
    second = post(client, new, change, enable(new))
    assert not board(new)["items"]
    with engine.begin() as c:
        c.execute(
            text("""insert into life_copies(sender,recipient,record,version,content)
            select member_ref,:ref,gen_random_uuid(),0,'另一家' from memberships
            where family_id=:family and member_ref<>:ref limit 1"""),
            {"family": other["familyId"], "ref": ref},
        )
    send()
    assert len(board(b)["items"]) == 2 and len(board(new)["items"]) == 1
    post(client, b, change, first | {"enabled": False})
    assert not board(b)["items"] and len(board(new)["items"]) == 1
    post(client, new, change, second | {"enabled": False})
    assert not board(new)["items"]

    def spaces():
        return client.get("/v1/spaces", headers=bearer(b)).json()["items"]

    listed = spaces()
    assert {row["familyId"] for row in listed} == {h["familyId"], other["familyId"]}
    guest = next(row for row in listed if row["member"] == str(ref))
    assert guest["names"] == b["profile"]["nickname"]
    stale = next(s for s in board(b)["scopes"] if s["member"] == str(ref))
    with engine.begin() as c:
        c.execute(text("delete from memberships where member_ref=:ref"), {"ref": ref})
    assert [row["familyId"] for row in spaces()] == [h["familyId"]]
    post(client, b, change, stale | {"enabled": True}, 409)
    assert all(s["family"] == h["familyId"] for s in board(b)["scopes"])


def test_foreground(client, engine):
    from concurrent.futures import ThreadPoolExecutor

    a, b, _ = setup(client, engine, 9781, combined=False)
    url = "/v1/life"

    def enable(user):
        choice = client.get(url, headers=bearer(user)).json()["scopes"][0]
        return post(client, user, url + "/scope", dict(choice, enabled=True))

    scope = enable(a)
    enable(b)
    text = {
        "author": public(a),
        "family": scope["family"],
        "rosterVersion": scope["revision"],
        "record": str(uuid4()),
        "version": 0,
        "readers": [{"publicId": public(b)}],
        "content": "虚构春游",
    }
    send = {"scope": scope, "text": text}
    sample = {"scope": scope, "upload": {"sample": 2, "content": "fixture"}}
    for i in range(2):
        with ThreadPoolExecutor(2) as pool:
            upload = pool.submit(post, client, a, url + "/foreground", send)
            usage = pool.submit(post, client, a, url + "/sample", sample).result(timeout=10)
            upload.result(timeout=10)
        assert usage["usedBytes"] == 7 and usage["created"] == (i == 0)
    assert len(client.get(url, headers=bearer(b)).json()["items"]) == 1
    post(client, a, url + "/foreground", dict(send, text=dict(text, content="冲突")), 409)
    post(client, a, url + "/stop", {"author": public(a), "record": text["record"]})
    post(client, a, url + "/foreground", send, 409)
    post(client, a, url + "/scope", dict(scope, enabled=False))
    for endpoint, data in [("/foreground", send), ("/sample", sample)]:
        post(client, a, url + endpoint, data, 409)
        post(client, b, url + endpoint, data, 409)
    enable(a)
    post(client, a, url + "/sample", sample, 409)


def test_simultaneous_partner_shares(client, engine):
    """Reciprocal previews and sends must lock the same two accounts in the same order."""
    from concurrent.futures import ThreadPoolExecutor
    from threading import Barrier

    a, b, _ = setup(client, engine, 5260, combined=False)
    url = "/v1/life"
    for user in (a, b):
        scope = client.get(url, headers=bearer(user)).json()["scopes"][0]
        post(client, user, url + "/scope", dict(scope, enabled=True))

    def body(author, recipient):
        return {
            "author": public(author),
            "family": scope["family"],
            "rosterVersion": scope["revision"],
            "record": str(uuid4()),
            "version": 0,
            "readers": [{"publicId": public(recipient)}],
        }

    payloads = [body(a, b), body(b, a)]

    def share(start, user, data, send):
        start.wait(timeout=10)
        if send:
            post(client, user, url, dict(data, content="虚构纸船"))
        else:
            assert post(client, user, url + "/check", data) == data

    with ThreadPoolExecutor(2) as pool:
        for send in (False, False, False, True):
            start = Barrier(2)
            futures = [
                pool.submit(share, start, user, data, send)
                for user, data in zip((a, b), payloads, strict=True)
            ]
            for future in futures:
                future.result(timeout=15)
    for user, received in ((a, payloads[1]), (b, payloads[0])):
        items = client.get(url, headers=bearer(user)).json()["items"]
        assert [row["record"] for row in items if row["incoming"]] == [received["record"]]


def test_explicit_reshare_after_stop_rejects_delayed_writes(client, engine):
    a, b, _ = setup(client, engine, 9690, combined=False)
    h = home(client, a)
    url = "/v1/life"

    def board(user):
        return client.get(url, headers=bearer(user)).json()

    post(client, b, url + "/scope", board(b)["scopes"][0] | {"enabled": True})
    key = {"author": public(a), "record": str(uuid4())}
    original = {
        **key,
        "family": h["familyId"],
        "rosterVersion": h["rosterVersion"],
        "readers": [{"publicId": public(b)}],
        "version": 0,
        "content": "虚构纸船",
    }
    post(client, a, url, original)
    assert len(board(b)["items"]) == 1
    for generation in (1, 2):
        stop = key | ({"shareGeneration": generation - 1} if generation > 1 else {})
        receipt = post(client, a, url + "/stop", stop)
        assert receipt["shareGeneration"] == generation
        assert post(client, a, url + "/stop", stop) == receipt
        assert board(b)["items"] == []
        assert board(a)["shares"] == [receipt | {"stopped": True}]
        post(client, a, url, original | {"version": 20}, 409)
        again = original | {"shareGeneration": generation}
        check = {k: v for k, v in again.items() if k != "content"}
        post(client, b, url + "/check", check, 409)
        post(client, a, url + "/check", check | {"rosterVersion": 0}, 409)
        assert post(client, a, url + "/check", check) == check
        assert board(b)["items"] == []
        post(client, a, url, again)
        post(client, a, url, again)
        post(client, a, url, original | {"version": 50, "content": "旧请求"}, 409)
        post(client, a, url + "/stop", stop, 409)
        assert board(a)["shares"] == [receipt | {"stopped": False}]
        assert [item["content"] for item in board(b)["items"]] == ["虚构纸船"]
        assert not board(b).get("shares")
        original = again


def test_sample_locks_quota_peers_before_family(client, engine, monkeypatch):
    """Check actual row locks without depending on UUID order or thread timing."""
    from sqlalchemy import select
    from sqlalchemy.exc import OperationalError

    from yangyang.family import life
    from yangyang.identity.models import Account

    a, b, _ = setup(client, engine, 9786, combined=False)
    url = "/v1/life"
    scope = client.get(url, headers=bearer(a)).json()["scopes"][0]
    scope = post(client, a, url + "/scope", dict(scope, enabled=True))
    verify = life.verify_foreground
    checked = []

    def probe(scope, current, db):
        for actor in (a, b):
            stmt = select(Account.account_id).where(Account.public_id == public(actor))
            with engine.connect() as conn:
                try:
                    conn.execute(stmt.with_for_update(nowait=True))
                except OperationalError as error:
                    assert error.orig.sqlstate == "55P03"
                    checked.append(public(actor))
        return verify(scope, current, db)

    monkeypatch.setattr(life, "verify_foreground", probe)
    sample = {"scope": scope, "upload": {"sample": 2, "content": "fixture"}}
    assert post(client, a, url + "/sample", sample)["created"]
    assert checked == [public(a), public(b)]
