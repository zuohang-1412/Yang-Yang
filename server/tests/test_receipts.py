from concurrent.futures import ThreadPoolExecutor
from uuid import uuid4

import pytest
from sqlalchemy import text

from .support import bearer
from .test_child_registration import pair
from .test_invitations import register
from .test_parent_invitations import post

E = "/v1/expenses"
A = "/v1/assignments"
OPTIONS = A + "/purchase/options"
RECEIVE = A + "/purchase/receive"


def uid():
    return str(uuid4())


def mark(client, a, b, ref):
    todo = post(client, a, A, {"todo": uid(), "recipient": ref, "title": "洗衣液", "planned": 2})
    op = {"revision": 0, "requestId": todo["items"][-1]["requestId"]}
    post(client, b, A + "/purchase/join", dict(op, local=uid()))
    for i, u in enumerate([a, b]):
        post(client, u, A + "/complete", dict(op, operatedMs=101 + i, count=2 + i, paid=3601))
    return op


def bill(book, key):
    return {
        "author": book["owner"],
        "relation": book["relation"],
        "operation": key,
        "label": "私人备注",
        "month": 202612,
        "cents": 3600,
        "ownPaid": 3600,
        "peerPaid": 0,
        "beneficiary": "both",
        "uses": [{"label": "日用品", "cents": 3600}],
    }


def receive(op, choice, split=False):
    return dict(
        op,
        bill=choice["bill"],
        senderMs=101,
        recipientMs=102,
        intent=uid(),
        side="sender",
        split=split,
        applied=False,
    )


@pytest.mark.parametrize("same", [True, False])
def test_duplicate_receipt(client, same):
    a, b, _ = pair(client, 7851 if same else 7854)

    def book(u):
        return client.get(E, headers=bearer(u)).json()["books"][0]

    op = mark(client, a, b, client.get(A, headers=bearer(a)).json()["people"][0]["ref"])
    key = uid()
    for u in (a, b):
        post(client, u, E, bill(book(u), key))
    choices = post(client, b, OPTIONS, op)["choices"]
    assert len(choices) == 2 and all(c["blocked"] for c in choices)
    post(client, b, RECEIVE, receive(op, choices[0]), 409)
    author = book(a)["owner"]
    rel = book(a)["relation"]
    post(
        client,
        a,
        E + "/reviews",
        {
            "author": author,
            "relation": rel,
            "operation": uid(),
            "mine": key,
            "peer": key,
            "same": same,
            "mineRefunded": 0,
            "peerRefunded": 0,
        },
    )
    choices = post(client, b, OPTIONS, op)["choices"]
    one = receive(op, choices[0], not same)
    post(client, b, RECEIVE, dict(one, senderMs=0), 409)
    post(client, b, RECEIVE, dict(one, applied=True), 409)
    with ThreadPoolExecutor(4) as pool:
        for applied in (False, True):
            list(
                pool.map(
                    lambda _, applied=applied: post(client, b, RECEIVE, dict(one, applied=applied)),
                    range(4),
                )
            )
    two = dict(receive(op, choices[1], True), side="recipient")
    if same:
        post(client, b, RECEIVE, two, 409)
    else:
        assert post(client, b, OPTIONS, op)["status"] == "收货处理中"
        post(client, b, RECEIVE, two)
        post(client, b, RECEIVE, dict(two, applied=True))
    done = post(client, b, OPTIONS, op)
    assert done["choices"] == [] and done["status"] == "采购完成"
    assert len(done["linked"]) == (1 if same else 2)
    budget = {
        "author": author,
        "relation": rel,
        "operation": uid(),
        "month": 202612,
        "category": "日用品",
        "action": "view",
        "cents": 0,
        "creator": author,
        "target": rel,
        "label": "",
    }
    total = 3600 if same else 7200
    assert post(client, a, E + "/budget", budget)["spent"] == total
    post(
        client,
        a,
        E + "/refunds",
        {
            "author": author,
            "relation": rel,
            "operation": uid(),
            "originalAuthor": author,
            "originalOperation": key,
            "cents": 1800,
        },
    )
    assert post(client, a, E + "/budget", budget)["spent"] == total - 1800
    assert post(client, b, OPTIONS, op)["status"] == "采购完成"
    assert len(book(a)["entries"]) == 2


@pytest.mark.parametrize("mode", ["revoke", "race", "resume"])
def test_shared_receipt_race(client, engine, mode):
    n = {"revoke": 7860, "race": 7865, "resume": 7870}[mode]
    a, _b, h = pair(client, n)
    guest = register(client, n + 2)
    outside = register(client, n + 3)
    with engine.begin() as c:
        c.execute(
            text("""insert into memberships(family_id,person_id,manages_roster)
            select :fid,person_id,false from people join accounts using(account_id)
            where public_id=:pid"""),
            {"fid": h["familyId"], "pid": guest["profile"]["yangyangId"]},
        )
    data = client.get(E, headers=bearer(a)).json()
    ref = data["recipients"][0]["member"]
    op = mark(client, a, guest, ref)
    row = bill(data["books"][0], uid())
    post(client, a, E, row)
    share = {k: row[k] for k in ["author", "relation", "operation"]} | {"member": ref}

    def change(v):
        return post(client, a, E + "/share", dict(share, version=v))

    change(1)
    choice = post(client, guest, OPTIONS, op)["choices"][0]
    assert "私人" not in str(choice)
    assert (
        choice["bill"]
        == client.get(E + "/received", headers=bearer(guest)).json()["received"][0]["receipt"]
    )
    body = receive(op, choice)
    post(client, outside, RECEIVE, body, 404)
    change(2)
    post(client, guest, RECEIVE, body, 409)
    change(3)

    def send(pair):
        u, payload = pair
        return client.post(RECEIVE, headers=bearer(u), json=payload).status_code

    with ThreadPoolExecutor(3) as pool:
        own = receive(op, post(client, a, OPTIONS, op)["choices"][0])
        assert own["bill"] != body["bill"]
        if mode == "race":
            codes = list(pool.map(send, [(guest, body), (a, own)]))
            assert sorted(codes) == [200, 409]
            winner = (guest, body) if codes[0] == 200 else (a, own)
        else:
            if mode == "resume":
                post(client, guest, RECEIVE, body)
                change(4)
            else:
                revoke = pool.submit(change, 4)
                code = pool.submit(send, (guest, body)).result()
                revoke.result()
                assert code in [200, 409]
            assert not post(client, guest, OPTIONS, op)["choices"]
            for applied in (False, True):
                post(
                    client,
                    guest,
                    RECEIVE,
                    dict(body, applied=applied),
                    404 if mode == "resume" or code == 200 else 409,
                )
            change(5)
            post(client, guest, RECEIVE, body)
            post(client, a, RECEIVE, own, 409)
            winner = guest, body
        post(client, winner[0], RECEIVE, dict(winner[1], applied=True))
    assert post(client, a, OPTIONS, op)["status"] == "采购完成"
    with engine.begin() as c:
        assert (
            c.scalar(
                text("select count(*) from purchase_receipts where request_id=:id"),
                {"id": op["requestId"]},
            )
            == 1
        )
        c.execute(
            text("update partnerships set first_stopped=now() where family_id=:fid"),
            {"fid": h["familyId"]},
        )
    post(client, winner[0], RECEIVE, winner[1], 404)


def test_receipt_session_and_revision(client, engine):
    a, b, _ = pair(client, 7880)
    ref = client.get(A, headers=bearer(a)).json()["people"][0]["ref"]
    op = mark(client, a, b, ref)
    book = client.get(E, headers=bearer(a)).json()["books"][0]
    payment = bill(book, uid())
    post(client, a, E, payment)
    choice = post(client, b, OPTIONS, op)["choices"][0]
    body = receive(op, choice)

    def trust(enabled):
        with engine.begin() as c:
            c.execute(
                text("""update device_sessions set trusted=:value
            where account_id=(select account_id from accounts where public_id=:id)"""),
                {"value": enabled, "id": b["profile"]["yangyangId"]},
            )

    trust(False)
    post(client, b, OPTIONS, op, 409)
    post(client, b, RECEIVE, body, 409)
    trust(True)
    post(client, b, RECEIVE, dict(body, revision=1), 404)
    post(client, b, RECEIVE, body)
    trust(False)
    post(client, b, RECEIVE, dict(body, applied=True), 409)
    assert post(client, a, OPTIONS, op)["status"] == "收货处理中"
    trust(True)
    post(client, b, RECEIVE, dict(body, applied=True))
    post(
        client,
        a,
        A + "/reopen",
        dict(op, seenSenderMs=101, seenRecipientMs=102, operatedMs=103),
        409,
    )
    post(client, a, A + "/trash", dict(op, senderMs=101, recipientMs=102, accepted=True), 409)
    assert post(client, a, OPTIONS, op)["status"] == "采购完成"
