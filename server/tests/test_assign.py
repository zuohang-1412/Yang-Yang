from uuid import uuid4

from sqlalchemy import text

from .support import bearer
from .test_invitations import register
from .test_parent_invitations import post, setup

URL = "/v1/assignments"


def test_assign(client, engine):
    a, b, _ = setup(client, engine, 9120, combined=False)
    x = register(client, 9124)

    def board(u):
        return client.get(URL, headers=bearer(u)).json()

    def devices():
        with engine.connect() as conn:
            return conn.execute(text("select * from device_sessions order by token_key")).all()

    before = devices()
    target = board(a)["people"][0]
    body = {"todo": str(uuid4()), "recipient": target["ref"], "title": "买水"}
    post(client, x, URL, body, 404)
    for _ in range(2):
        row = post(client, a, URL, body)["items"][0]
        assert not row["accepted"]
    assert board(x)["items"] == []
    accept = {"requestId": row["requestId"]}
    for u in (a, x):
        post(client, u, URL + "/accept", accept, 404)
    for _ in range(2):
        assert post(client, b, URL + "/accept", accept)["items"][0]["accepted"]
    assert len(board(a)["items"]) == 1 and board(a)["items"][0]["accepted"]
    due = dict(accept, revision=0, dueMs=1800000000000)
    for user in (x, b):
        post(client, user, URL + "/due", due, 404)
    post(client, a, URL + "/due", due)
    assert board(b)["items"][0]["dueMs"] == due["dueMs"]
    post(client, a, URL + "/due", dict(due, dueMs=0), 404)
    post(client, a, URL, body, 404)
    post(client, a, URL + "/due", dict(due, revision=1, dueMs=0))
    assert board(b)["items"][0]["dueMs"] == 0
    post(client, a, URL + "/due", due, 404)
    newer = post(client, a, URL, dict(body, todo=str(uuid4()), dueMs=due["dueMs"]))["items"]
    req = next(r for r in newer if not r["accepted"])
    stale = {"requestId": req["requestId"], "revision": 1}
    post(client, a, URL + "/due", dict(stale, dueMs=0))
    post(client, b, URL + "/accept", stale, 404)
    post(client, b, URL + "/accept", {"requestId": req["requestId"]}, 404)
    post(client, b, URL + "/accept", dict(stale, revision=2))
    assert devices() == before
    pending = post(client, a, URL, dict(body, todo=str(uuid4())))["items"]
    invitation = next(item for item in pending if not item["accepted"])
    delete = {
        "requestId": invitation["requestId"],
        "revision": 0,
        "accepted": False,
        "senderMs": 0,
        "recipientMs": 0,
    }
    post(client, b, URL + "/trash", delete, 404)
    post(client, a, URL + "/trash", delete)
    post(client, b, URL + "/accept", {"requestId": invitation["requestId"]}, 404)
    assert len(board(b)["items"]) == 2
    pending = post(client, a, URL, dict(body, todo=str(uuid4())))["items"]
    with engine.begin() as conn:
        conn.execute(
            text("update accounts set active=false where public_id=:id"),
            {"id": a["profile"]["yangyangId"]},
        )
    assert not board(b)["items"]
    for item in pending:
        post(client, b, URL + "/accept", {"requestId": item["requestId"]}, 404)


def test_cross_home(client, engine):
    from concurrent.futures import ThreadPoolExecutor

    a, b, _ = setup(client, engine, 9130, combined=False)
    c, d, _ = setup(client, engine, 9140, combined=False)
    with engine.begin() as conn:
        conn.execute(
            text("""insert into memberships(family_id,person_id,manages_roster)
  select m.family_id,p.person_id,false from memberships m,people p
  where m.member_ref=:ref and p.account_id=(select account_id from accounts where public_id=:id)"""),
            {
                "ref": client.get(URL, headers=bearer(c)).json()["people"][0]["ref"],
                "id": a["profile"]["yangyangId"],
            },
        )

    def board(u):
        return client.get(URL, headers=bearer(u)).json()

    people = board(a)["people"]
    assert len(people) == 3
    todo = str(uuid4())

    def send(p):
        return client.post(
            URL, json={"todo": todo, "recipient": p["ref"], "title": "买水"}, headers=bearer(a)
        ).status_code

    with ThreadPoolExecutor(3) as pool:
        assert sorted(pool.map(send, people)) == [200, 404, 404]
    assert sum(len(board(u)["items"]) for u in (b, c, d)) == 1
    row = post(
        client,
        a,
        URL,
        {
            "todo": str(uuid4()),
            "recipient": next(p["ref"] for p in people if b["profile"]["yangyangId"] in p["name"]),
            "title": "取件",
        },
    )
    req = next(r for r in row["items"] if r["title"] == "取件")
    edit = {"requestId": req["requestId"], "revision": req["revision"], "title": "西门约会"}
    post(client, a, URL + "/edit", edit, 404)
    assert edit["title"] not in str(board(b))
    post(client, b, URL + "/accept", {"requestId": req["requestId"]})
    post(client, a, URL + "/edit", edit)
    assert any(r["title"] == edit["title"] for r in board(b)["items"])
    with engine.begin() as conn:
        conn.execute(
            text(
                "update partnerships set ended_at=now() where family_id=(select family_id from memberships where member_ref=:ref)"
            ),
            {"ref": board(b)["people"][0]["ref"]},
        )
    assert not board(b)["items"]
    post(client, b, URL + "/accept", {"requestId": req["requestId"]}, 404)
    post(client, a, URL + "/edit", dict(edit, revision=1), 404)
    assert edit["title"] not in str(board(a))


def test_complete(client, engine):
    from concurrent.futures import ThreadPoolExecutor

    a, b, _ = setup(client, engine, 9870, combined=False)
    x = register(client, 9874)

    def read(u):
        return client.get(URL, headers=bearer(u)).json()

    target = read(a)["people"][0]["ref"]
    row = post(
        client, a, URL, {"todo": str(uuid4()), "recipient": target, "title": "取件", "dueMs": 60000}
    )["items"][0]
    body = {"requestId": row["requestId"], "revision": 1}
    path = URL + "/complete"
    for u in (a, b):
        post(client, u, path, body, 404)
    post(client, b, URL + "/accept", body)
    post(client, x, path, body, 404)
    post(client, a, path, dict(body, revision=0), 404)

    def trust(value):
        with engine.begin() as conn:
            conn.execute(
                text("""update device_sessions set trusted=:value
            where account_id=(select account_id from accounts where public_id=:id)"""),
                {"value": value, "id": a["profile"]["yangyangId"]},
            )

    trust(False)
    for endpoint in (path, URL + "/reopen"):
        post(client, a, endpoint, body, 409)
    trust(True)
    with ThreadPoolExecutor(4) as pool:
        list(
            pool.map(
                lambda u: post(client, u, path, dict(body, operatedMs=101 if u == a else 202)),
                [a, b, b, a],
            )
        )
    (first,) = read(a)["items"]
    assert first["senderOperation"] and first["recipientOperation"]
    assert first["senderOperation"] != first["recipientOperation"]
    assert post(client, b, path, body)["items"] == read(b)["items"]
    assert first["senderMs"] and first["recipientMs"] and first["dueMs"] == 60000
    assert post(client, a, path, body)["items"] == [first]
    assert read(b)["items"][0]["senderMs"] == first["senderMs"]
    post(client, a, URL + "/due", dict(body, dueMs=0), 404)
    undo = URL + "/reopen"
    assert (first["senderMs"], first["recipientMs"]) == (101, 202)
    post(client, x, undo, body, 404)
    request = dict(body, operatedMs=303, seenSenderMs=101, seenRecipientMs=202)
    for stale in (body, dict(request, operatedMs=0), dict(request, seenRecipientMs=0)):
        post(client, b, undo, stale, 409)
    assert read(a)["items"] == [first]
    with ThreadPoolExecutor(3) as pool:
        list(pool.map(lambda _: post(client, b, undo, request), range(3)))
    for op in (undo, path):
        post(client, a, op, body, 404)
    (second,) = read(a)["items"]
    assert second["accepted"] and second["dueMs"] == 60000
    assert not second["senderMs"] and not second["recipientMs"]
    (past,) = second["history"]
    assert past["senderMs"] == first["senderMs"]
    assert past["recipientMs"] == first["recipientMs"]
    assert past["reopenedMs"] == 303
    assert not past["reopenedBySender"]
    new = dict(body, revision=2)
    post(client, a, undo, new, 409)
    again = post(client, a, path, new)["items"][0]
    assert again["senderOperation"] != first["senderOperation"]
    assert past["senderOperation"] == first["senderOperation"]
    assert past["recipientOperation"] == first["recipientOperation"]
    assert post(client, b, undo, request)["items"] == read(b)["items"]
    assert read(a)["items"] == [again]
    edit = dict(new, title="约会改到西门")
    for user in (b, x):
        post(client, user, URL + "/edit", edit, 404)
    with ThreadPoolExecutor(2) as pool:
        codes = pool.map(
            lambda title: (
                client.post(
                    URL + "/edit", headers=bearer(a), json=dict(edit, title=title)
                ).status_code
            ),
            ["约会改到西门", "约会改到东门"],
        )
        assert sorted(codes) == [200, 404]
    changed = read(a)["items"][0]
    assert changed["title"] in ("约会改到西门", "约会改到东门")
    assert changed == dict(again, title=changed["title"], revision=3)
    assert read(b)["items"][0]["title"] == changed["title"]
    with engine.begin() as conn:
        conn.execute(
            text("""insert into memberships(family_id,person_id,manages_roster)
            select m.family_id,p.person_id,false from memberships m,people p
            where m.member_ref=:ref and p.account_id=(
            select account_id from accounts where public_id=:id)"""),
            {"ref": target, "id": x["profile"]["yangyangId"]},
        )
    assert len(read(x)["people"]) == 2
    assert not read(x)["items"]
    post(client, x, URL + "/edit", dict(edit, revision=3), 404)
    post(client, a, undo, new, 404)
    post(
        client, a, undo, dict(new, revision=3, operatedMs=404, seenSenderMs=again["senderMs"]), 409
    )
    post(
        client,
        a,
        undo,
        dict(new, revision=3, operatedMs=404, seenSenderMs=again["senderMs"], seenRecipientMs=0),
    )
    trash = URL + "/trash"
    snapshot = dict(body, revision=4, accepted=True, senderMs=0, recipientMs=0)
    for user in (x, b):
        post(client, user, trash, snapshot, 404)
    post(client, a, trash, dict(snapshot, accepted=False), 404)
    post(client, a, trash, dict(snapshot, revision=3), 404)
    assert (
        client.post(trash, json=snapshot, headers={"Authorization": "Bearer expired"}).status_code
        == 401
    )
    with ThreadPoolExecutor(2) as pool:
        codes = list(
            pool.map(
                lambda _: client.post(trash, json=snapshot, headers=bearer(a)).status_code, range(2)
            )
        )
    assert codes == [200, 200]
    with engine.connect() as connection:
        assert connection.execute(
            text("SELECT title,due_ms,history FROM assignments WHERE todo=:todo"),
            {"todo": row["todo"]},
        ).one() == ("", 0, [])
    receipt = read(a)["deleted"]
    assert receipt[0]["todo"] == row["todo"] and receipt[0]["deletedMs"] > 0
    assert post(client, a, trash, snapshot)["deleted"] == receipt
    post(client, b, trash, snapshot, 404)
    post(client, a, trash, dict(snapshot, senderMs=1), 404)
    assert not read(b)["deleted"]
    for endpoint in (path, undo, URL + "/accept"):
        post(client, b, endpoint, dict(body, revision=5), 404)
    post(client, a, URL + "/edit", dict(edit, revision=5), 404)
    post(client, a, URL + "/due", dict(body, revision=5, dueMs=0), 404)
    post(
        client,
        a,
        URL,
        {
            "todo": row["todo"],
            "recipient": target,
            "title": changed["title"],
            "dueMs": changed["dueMs"],
        },
        404,
    )
    assert not read(a)["items"] and not read(b)["items"]


def test_f09_lost_creation_reply_after_family_update(client, engine):
    from concurrent.futures import ThreadPoolExecutor

    from fastapi.testclient import TestClient

    author, recipient, _ = setup(client, engine, 9840, combined=False)
    independent = TestClient(client.app)

    def read():
        return independent.get(URL, headers=bearer(author)).json()

    original = {
        "todo": str(uuid4()),
        "recipient": read()["people"][0]["ref"],
        "title": "虚构取件",
    }
    assert not read()["items"]
    post(client, author, URL, original)  # Lose the creation reply.
    (incoming,) = independent.get(URL, headers=bearer(recipient)).json()["items"]
    decision = {"requestId": incoming["requestId"], "revision": incoming["revision"]}
    post(independent, recipient, URL + "/accept", decision)
    post(independent, recipient, URL + "/complete", dict(decision, operatedMs=456))
    (updated,) = read()["items"]
    assert updated["accepted"] and updated["recipientMs"] == 456
    assert updated["requestId"] == incoming["requestId"]
    with ThreadPoolExecutor(2) as pool:
        replies = [pool.submit(post, c, author, URL, original) for c in (client, independent)]
        assert all(r.result()["items"] == [updated] for r in replies)
    post(client, author, URL, dict(original, title="不同内容"), 404)
    assert read()["items"] == [updated]
    independent.close()


def test_rotate_chores(client, engine):
    from concurrent.futures import ThreadPoolExecutor

    a, b, _ = setup(client, engine, 6770, combined=False)

    def read(user):
        return client.get(URL, headers=bearer(user)).json()

    target = read(a)["people"][0]["ref"]
    original = post(client, a, URL, {"todo": str(uuid4()), "recipient": target, "title": "买菜"})[
        "items"
    ][0]
    key = {"requestId": original["requestId"], "revision": 0}
    rotate = URL + "/rotate"
    post(client, b, rotate, key, 404)
    post(client, b, URL + "/accept", key)
    post(client, b, rotate, key, 404)
    post(client, a, URL + "/complete", dict(key, operatedMs=101))
    post(client, a, rotate, key, 404)
    post(client, b, rotate, dict(key, revision=1), 404)
    with ThreadPoolExecutor(3) as pool:
        replies = list(pool.map(lambda _: post(client, b, rotate, key), range(3)))
    for reply in replies:
        assert len(reply["items"]) == 2
    first, second = sorted(read(a)["items"], key=lambda r: r["incoming"])
    assert first["requestId"] == key["requestId"]
    assert (first["senderMs"], first["recipientMs"]) == (101, 0)
    assert first["hasNext"] and not first["rotated"]
    assert second["rotated"] and not second["hasNext"]
    assert second["incoming"] and not second["accepted"]
    assert second["title"] == "买菜" and second["todo"] != first["todo"]
    assert not second["senderMs"] and not second["recipientMs"]
    reverse = {"requestId": second["requestId"], "revision": 0}
    post(client, a, URL + "/accept", reverse)
    post(client, b, rotate, key)
    assert len(read(b)["items"]) == 2 and all(r["accepted"] for r in read(b)["items"])
    # Discard the rotation response and remove its source before reconnecting.
    post(client, a, URL + "/reopen", dict(key, operatedMs=203, seenSenderMs=101, seenRecipientMs=0))
    assert next(r for r in read(b)["items"] if r["incoming"])["hasNext"]
    post(client, b, rotate, key, 404)
    post(client, a, URL + "/trash", dict(key, revision=1, accepted=True, senderMs=0, recipientMs=0))
    (remaining,) = read(b)["items"]
    assert remaining["rotated"] and not remaining["incoming"]
    assert remaining["requestId"] == reverse["requestId"]
    post(client, b, URL + "/complete", dict(reverse, operatedMs=304))
    assert read(a)["items"][0]["senderMs"] == 304
    with engine.begin() as conn:
        conn.execute(
            text(
                "update partnerships set ended_at=now() where family_id="
                "(select family_id from memberships where member_ref=:ref)"
            ),
            {"ref": target},
        )
    post(client, b, rotate, key, 404)
    assert not read(a)["items"] and not read(b)["items"]


def test_purchase(client, engine):
    from concurrent.futures import ThreadPoolExecutor

    a, b, _ = setup(client, engine, 9210, combined=False)

    def board(u):
        return client.get(URL, headers=bearer(u)).json()

    body = {
        "todo": str(uuid4()),
        "recipient": board(a)["people"][0]["ref"],
        "title": "洗衣液",
        "planned": 2,
    }
    with ThreadPoolExecutor(2) as pool:
        list(pool.map(lambda _: post(client, a, URL, body), range(2)))
    (row,) = board(b)["items"]
    op = {"requestId": row["requestId"], "revision": 0}
    joins = [(a, dict(op, local=str(uuid4()))), (b, dict(op, local=str(uuid4())))]
    outsider = register(client, 9215)
    post(client, outsider, URL + "/purchase/join", joins[0][1], 404)
    for _ in range(2):
        with ThreadPoolExecutor(2) as pool:
            list(pool.map(lambda p: post(client, p[0], URL + "/purchase/join", p[1]), joins))
    (pending,) = board(b)["items"]
    assert pending["accepted"] and pending["incoming"] and not pending["senderMs"]
    assert pending["requestId"] == op["requestId"] and pending["todo"] == body["todo"]
    one = dict(op, operatedMs=1700000000100, count=2, paid=3601)
    two = dict(op, operatedMs=1700000000200, count=3, paid=4201)
    post(client, a, URL + "/complete", dict(one, operatedMs=0), 422)
    with ThreadPoolExecutor(2) as pool:
        list(
            pool.map(
                lambda pair: post(client, pair[0], URL + "/complete", pair[1]), [(b, two), (a, one)]
            )
        )
    (row,) = board(b)["items"]
    assert (
        row["incoming"]
        and row["senderMs"] == one["operatedMs"]
        and row["recipientMs"] == two["operatedMs"]
    )
    assert row["senderCount"] == 2 and row["recipientPaid"] == 4201
    assert (
        post(client, a, URL + "/complete", dict(one, operatedMs=1900000000000))["items"]
        == board(a)["items"]
    )
    post(client, a, URL + "/complete", two, 409)
    post(
        client,
        b,
        URL + "/reopen",
        dict(
            op,
            operatedMs=1800000000000,
            seenSenderMs=row["senderMs"],
            seenRecipientMs=row["recipientMs"],
        ),
    )
    post(client, a, URL + "/complete", one, 404)
    (row,) = board(a)["items"]
    assert row["senderCount"] == 0 and row["history"][0]["senderPaid"] == 3601
    post(client, a, URL + "/trash", dict(op, revision=1, accepted=True, senderMs=0, recipientMs=0))
    post(client, b, URL + "/complete", dict(two, revision=1), 404)
    assert not board(b)["items"]

    next_body = dict(body, todo=str(uuid4()))
    new = post(client, a, URL, next_body)["items"][0]
    assert new["requestId"] != op["requestId"]
    assert len(post(client, a, URL, dict(body, todo=str(uuid4())))["items"]) == 2
    with engine.begin() as conn:
        conn.execute(
            text(
                "update partnerships set ended_at=now() where family_id=(select family_id from memberships where member_ref=:ref)"
            ),
            {"ref": body["recipient"]},
        )
    assert not board(b)["items"]
    post(client, b, URL + "/purchase/join", dict(joins[1][1], requestId=new["requestId"]), 404)


def test_restock_withdraw_or_join(client, engine):
    from concurrent.futures import ThreadPoolExecutor

    a, b, _ = setup(client, engine, 9810, combined=False)

    def board(u):
        return client.get(URL, headers=bearer(u)).json()

    person = board(a)["people"][0]["ref"]
    for race in (False, True):
        body = {
            "todo": str(uuid4()),
            "title": "采购 · 米 × 3 袋",
            "recipient": person,
            "planned": 3,
        }
        post(client, a, URL, body)
        post(client, a, URL, dict(body, planned=5), 404)
        (original,) = board(b)["items"]
        assert not original["accepted"]
        op = {"requestId": original["requestId"], "revision": 0}
        withdraw = dict(op, accepted=False, senderMs=0, recipientMs=0)
        join = dict(op, local=str(uuid4()))
        if race:
            with ThreadPoolExecutor(2) as pool:
                results = list(
                    pool.map(
                        lambda p: client.post(URL + p[0], headers=bearer(p[1]), json=p[2]),
                        [("/trash", a, withdraw), ("/purchase/join", b, join)],
                    )
                )
            assert sorted(r.status_code for r in results) == [200, 404]
            if board(b)["items"]:
                assert board(a)["items"][0]["accepted"]
                return
        else:
            post(client, a, URL + "/trash", withdraw)
        post(client, a, URL + "/trash", withdraw)
        post(client, b, URL + "/purchase/join", join, 404)
        post(client, a, URL, body, 404)
        assert not board(b)["items"]


def test_selected_purchase_visibility(client, engine):
    a, b, _ = setup(client, engine, 9940, combined=False)
    c, d, _ = setup(client, engine, 9944, combined=False)

    def board(user):
        return client.get(URL, headers=bearer(user)).json()

    target = board(a)["people"][0]["ref"]
    with engine.begin() as conn:
        conn.execute(
            text("""insert into memberships(family_id,person_id,manages_roster)
                select m.family_id,p.person_id,false from memberships m,people p
                where m.member_ref=:ref and p.account_id=(
                select account_id from accounts where public_id=:id)"""),
            {"ref": board(c)["people"][0]["ref"], "id": a["profile"]["yangyangId"]},
        )
    body = {"todo": str(uuid4()), "recipient": target, "title": "采购 · 毛巾 × 3 条", "planned": 3}
    for _ in range(2):
        post(client, a, URL, body)
    (row,) = board(b)["items"]
    assert (row["title"], row["planned"]) == (body["title"], 3)
    assert not board(c)["items"] and not board(d)["items"]
    op = {"requestId": row["requestId"], "revision": 0, "local": str(uuid4())}
    post(client, c, URL + "/purchase/join", op, 404)
    with engine.begin() as conn:
        conn.execute(
            text("""update partnerships set ended_at=now()
                where family_id=(select family_id from memberships where member_ref=:ref)"""),
            {"ref": target},
        )
    assert not board(b)["items"] and not board(a)["items"]
    post(client, b, URL + "/purchase/join", op, 404)
