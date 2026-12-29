from concurrent.futures import ThreadPoolExecutor
from uuid import uuid4

from .support import bearer
from .test_child_registration import pair
from .test_families import ACCEPT, send
from .test_invitations import register
from .test_parent_invitations import post

URL = "/v1/expenses"


def test_expenses(client):
    a, b, h = pair(client, 9884)
    x = register(client, 9886)

    def books(user):
        return client.get(URL, headers=bearer(user)).json()["books"]

    book = books(a)[0]
    body = {
        "author": book["owner"],
        "relation": book["relation"],
        "operation": str(uuid4()),
        "label": "车票",
        "cents": 12000,
        "ownPaid": 7000,
        "peerPaid": 5000,
        "beneficiary": "peer",
        "uses": [{"label": "旅行", "cents": 8000}, {"label": "餐饮", "cents": 4000}],
    }
    for u in (x, b):
        post(client, u, URL, body, 404)
    for patch in [
        {"ownPaid": 6999},
        {"uses": body["uses"][:1]},
        {"cents": 12000.0},
        {"peerPaid": -1},
        {"label": " "},
        {"label": "👍🏽" * 30},
        {"uses": [{"label": "👍🏽" * 30, "cents": 12000}]},
    ]:
        post(client, a, URL, body | patch, 422)

    def submit(data):
        return client.post(URL, json=data, headers=bearer(a)).status_code

    with ThreadPoolExecutor(4) as pool:
        assert list(pool.map(submit, [body] * 4)) == [200] * 4
        assert books(b)[0]["entries"] == [body | {"month": 0}]
        assert submit(body | {"label": "改名"}) == 409
        assert submit(body | {"operation": str(uuid4())}) == 200
        race = body | {
            "operation": str(uuid4()),
            "cents": 1,
            "ownPaid": 1,
            "peerPaid": 0,
            "uses": [{"label": "旅行", "cents": 1}],
        }
        pending = pool.submit(submit, race)
        post(
            client,
            b,
            "/v1/partnership",
            {"familyId": h["familyId"], "action": "end", "rosterVersion": 1},
        )
        status = pending.result()
        assert status in (200, 404)
    assert submit(body) == 200 and submit(race) == status
    assert submit(body | {"operation": str(uuid4())}) == 404
    assert books(x) == []
    post(client, x, ACCEPT, send(client, a, x))
    assert submit(body) == 200
    assert submit(body | {"operation": str(uuid4())}) == 404
    assert books(x)[0]["entries"] == []
    assert books(a)[0]["active"] and not books(a)[0]["entries"]
    for who in (a, b):
        old = books(who)[-1]
        assert not old["active"]
        original = next(r for r in old["entries"] if r["operation"] == body["operation"])
        paid = original["ownPaid"] if original["author"] == old["owner"] else original["peerPaid"]
        assert paid == (7000 if who == a else 5000)
        assert sum(r["cents"] for r in old["entries"]) == 24000 + (status == 200)


def test_refunds(client):
    a, b, h = pair(client, 9890)
    x = register(client, 9892)

    def book(user):
        return client.get(URL, headers=bearer(user)).json()["books"][0]

    first, second = book(a), book(b)
    ticket = {
        "author": first["owner"],
        "relation": first["relation"],
        "operation": str(uuid4()),
        "label": "车票",
        "cents": 30000,
        "ownPaid": 30000,
        "peerPaid": 0,
        "beneficiary": "both",
        "uses": [{"label": "旅行", "cents": 30000}],
    }
    post(client, a, URL, ticket)
    refund = {
        "author": second["owner"],
        "relation": first["relation"],
        "operation": str(uuid4()),
        "originalAuthor": ticket["author"],
        "originalOperation": ticket["operation"],
        "cents": 5000,
    }

    def send_refund(data, user=b):
        return client.post(URL + "/refunds", headers=bearer(user), json=data).status_code

    assert send_refund(refund, x) == 404
    assert send_refund(refund | {"originalAuthor": second["owner"]}) == 404
    post(client, b, URL, ticket | {"author": second["owner"]})
    for n in [0, -1, 0.5, True]:
        assert send_refund(refund | {"cents": n}) == 422
    with ThreadPoolExecutor(4) as pool:
        assert list(pool.map(send_refund, [refund] * 4)) == [200] * 4
        assert send_refund(refund | {"cents": 1}) == 409
        assert send_refund(refund | {"operation": str(uuid4())}) == 200
        for user in (a, b):
            rows = book(user)["refunds"]
            assert len(rows) == 2 and len({r["operation"] for r in rows}) == 2
            assert all(r["originalAuthor"] == ticket["author"] for r in rows)
            assert 30000 - sum(r["cents"] for r in rows) == 20000
            assert ticket | {"month": 0} in book(user)["entries"]

        def fresh(n):
            return refund | {"operation": str(uuid4()), "cents": n}

        assert sorted(pool.map(send_refund, [fresh(19999), fresh(19999)])) == [200, 409]
        assert send_refund(fresh(2)) == 409
        assert send_refund(fresh(1)) == 200
        assert send_refund(fresh(1)) == 409
        assert send_refund(fresh(30000) | {"originalAuthor": second["owner"]}) == 200
    unspent = ticket | {"operation": str(uuid4())}
    post(client, a, URL, unspent)
    post(
        client,
        b,
        "/v1/partnership",
        {"familyId": h["familyId"], "action": "end", "rosterVersion": 1},
    )
    assert send_refund(refund) == 200 and send_refund(fresh(1)) == 404
    assert not book(b)["active"] and len(book(b)["refunds"]) == 5
    post(client, x, ACCEPT, send(client, a, x))
    new = book(a)
    assert new["refunds"] == book(x)["refunds"] == []
    assert send_refund(fresh(1) | {"author": new["owner"], "relation": new["relation"]}, a) == 404
    for identity, user in [(second, b), (new, a)]:
        attempt = fresh(1) | {
            "author": identity["owner"],
            "relation": identity["relation"],
            "originalAuthor": first["owner"] if user == b else new["owner"],
            "originalOperation": unspent["operation"],
        }
        assert send_refund(attempt, user) == 404
    assert book(x)["refunds"] == [] and len(book(b)["refunds"]) == 5


def test_duplicates(client):
    a, b, h = pair(client, 9894)
    x = register(client, 9896)
    path = URL + "/reviews"

    def book(user):
        return client.get(URL, headers=bearer(user)).json()["books"][-1]

    left, right = book(a)["owner"], book(b)["owner"]
    rel, op = book(a)["relation"], str(uuid4())
    ticket = {
        "relation": rel,
        "operation": op,
        "label": "车票",
        "cents": 16800,
        "ownPaid": 16800,
        "peerPaid": 0,
        "beneficiary": "both",
        "uses": [{"label": "旅行", "cents": 16800}],
    }
    for user, author in [(a, left), (b, right)]:
        post(client, user, URL, ticket | {"author": author})
    review = {
        "relation": rel,
        "author": left,
        "operation": str(uuid4()),
        "mine": op,
        "peer": op,
        "same": True,
        "mineRefunded": 0,
        "peerRefunded": 0,
    }
    post(client, x, path, review, 404)
    refund = {
        "relation": rel,
        "author": left,
        "operation": str(uuid4()),
        "originalAuthor": right,
        "originalOperation": op,
        "cents": 6800,
    }
    post(client, a, URL + "/refunds", refund)
    post(client, a, path, review, 409)
    review["peerRefunded"] = 6800
    post(client, a, path, review)
    post(client, a, path, review)
    post(client, a, path, review | {"same": False}, 409)
    post(client, b, path, review | {"author": right, "same": False}, 409)
    post(client, a, URL + "/refunds", refund)

    def race(user):
        return client.post(
            URL + "/refunds",
            headers=bearer(user),
            json=refund
            | {
                "author": left if user == a else right,
                "originalAuthor": left if user == a else right,
                "operation": str(uuid4()),
                "cents": 10000,
            },
        ).status_code

    with ThreadPoolExecutor(2) as pool:
        assert sorted(pool.map(race, [a, b])) == [200, 409]
    assert len(book(b)["entries"]) == 2
    assert len(book(a)["refunds"]) == 2
    assert book(b)["reviews"] == [review]
    post(
        client,
        b,
        "/v1/partnership",
        {"familyId": h["familyId"], "action": "end", "rosterVersion": 1},
    )
    post(client, a, path, review)
    post(client, a, path, review | {"operation": str(uuid4())}, 404)
    post(client, x, ACCEPT, send(client, a, x))
    assert book(x)["reviews"] == []


def test_review_race_and_separate_balances(client):
    a, b, _ = pair(client, 9897)
    path = URL + "/reviews"

    def book(u):
        return client.get(URL, headers=bearer(u)).json()["books"][0]

    rel = book(a)["relation"]
    authors = [book(u)["owner"] for u in [a, b]]

    def buy(i):
        op = str(uuid4())
        post(
            client,
            [a, b][i],
            URL,
            {
                "author": authors[i],
                "operation": op,
                "relation": rel,
                "label": "车票",
                "cents": 16800,
                "ownPaid": 16800,
                "peerPaid": 0,
                "beneficiary": "both",
                "uses": [{"label": "旅行", "cents": 16800}],
            },
        )
        return op

    def choice(i, ops, same):
        return {
            "author": authors[i],
            "operation": str(uuid4()),
            "relation": rel,
            "mine": ops[i],
            "peer": ops[1 - i],
            "same": same,
            "mineRefunded": 0,
            "peerRefunded": 0,
        }

    ops = [buy(0), buy(1)]
    choices = [choice(i, ops, i == 0) for i in range(2)]

    def decide(i):
        return client.post(path, json=choices[i], headers=bearer([a, b][i])).status_code

    with ThreadPoolExecutor(2) as pool:
        codes = list(pool.map(decide, [0, 1]))
    assert sorted(codes) == [200, 409]
    assert book(a)["reviews"] == book(b)["reviews"] == [choices[codes.index(200)]]

    def full(i, op, status=200):
        post(
            client,
            a,
            URL + "/refunds",
            {
                "author": authors[0],
                "relation": rel,
                "operation": str(uuid4()),
                "originalAuthor": authors[i],
                "originalOperation": op,
                "cents": 16800,
            },
            status,
        )

    for same in [True, False]:
        pair_ops = [buy(0), buy(1)]
        third = buy(1)
        post(client, a, path, choice(0, pair_ops, same))
        if same:
            post(client, a, path, choice(0, [pair_ops[0], third], True), 409)
        full(0, pair_ops[0])
        full(1, pair_ops[1], 409 if same else 200)
        full(1, third)
        if not same:
            conflict = choice(0, [pair_ops[0], third], True)
            conflict.update(mineRefunded=16800, peerRefunded=16800)
            post(client, a, path, conflict, 409)
    assert len(book(b)["reviews"]) == 3


def test_splits(client):
    a, b, h = pair(client, 9930)
    x = register(client, 9932)

    def book(user):
        return client.get(URL, headers=bearer(user)).json()["books"][0]

    one, two = book(a)["owner"], book(b)["owner"]
    rel = book(a)["relation"]
    path = URL + "/splits"

    def uid():
        return str(uuid4())

    op, other = uid(), uid()
    ticket = {
        "author": one,
        "relation": rel,
        "operation": op,
        "label": "旅行",
        "cents": 12000,
        "ownPaid": 7000,
        "peerPaid": 5000,
        "beneficiary": "both",
        "uses": [{"label": "餐", "cents": 8000}, {"label": "车", "cents": 4000}],
    }
    post(client, a, URL, ticket)
    post(
        client,
        b,
        URL,
        ticket | {"author": two, "operation": other, "ownPaid": 12000, "peerPaid": 0},
    )
    d = {
        "author": two,
        "relation": rel,
        "operation": uid(),
        "originalAuthor": one,
        "originalOperation": op,
        "linked": False,
        "net": 12000,
        "ownReturned": 0,
        "mode": "ratio",
        "first": 1,
        "second": 1,
        "tailFirst": True,
        "firstShare": 6000,
        "secondShare": 6000,
    }
    for patch in [
        {"firstShare": 6001},
        {"mode": "amount"},
        {"first": True},
        {"first": 0, "second": 0},
    ]:
        post(client, b, path, d | patch, 422)
    for user in (x, a):
        post(client, user, path, d, 404)

    def submit(item):
        return client.post(path, json=item, headers=bearer(b)).status_code

    with ThreadPoolExecutor(3) as pool:
        assert list(pool.map(submit, [d] * 3)) == [200] * 3
    post(client, b, path, d | {"operation": uid()}, 409)
    post(client, b, path, d | {"mode": "units"}, 409)
    post(
        client,
        a,
        URL + "/reviews",
        {
            "author": one,
            "operation": uid(),
            "relation": rel,
            "mine": op,
            "peer": other,
            "same": True,
            "mineRefunded": 0,
            "peerRefunded": 0,
        },
    )
    post(client, b, path, d)
    post(client, b, path, d | {"operation": uid()}, 409)
    joined = d | {"operation": uid(), "linked": True}
    post(client, b, path, joined | {"originalAuthor": two, "originalOperation": other}, 409)
    post(client, b, path, joined)
    post(
        client,
        b,
        URL + "/refunds",
        {
            "author": two,
            "operation": uid(),
            "relation": rel,
            "originalAuthor": two,
            "originalOperation": other,
            "cents": 1,
        },
    )
    post(client, b, path, joined)
    post(client, b, path, joined | {"operation": uid()}, 409)
    current = joined | {"operation": uid(), "net": 11999, "secondShare": 5999, "mode": "units"}
    post(client, b, path, current | {"ownReturned": 2}, 409)
    post(client, b, path, current | {"tailFirst": False}, 422)
    other_request = current | {"author": one, "operation": uid()}
    with ThreadPoolExecutor(2) as pool:
        pending = pool.submit(submit, current)
        code = client.post(path, json=other_request, headers=bearer(a)).status_code
        assert sorted([pending.result(), code]) == [200, 409]
    for user in (a, b):
        data = book(user)
        assert len(data["entries"]) == 2 and len(data["splits"]) == 3
        active = [s for s in data["splits"] if s["linked"] and s["net"] == 11999]
        assert active in [[current], [other_request]]
    post(
        client,
        a,
        "/v1/partnership",
        {"familyId": h["familyId"], "action": "end", "rosterVersion": 1},
    )
    post(client, b, path, d)
    post(client, b, path, current | {"operation": uid()}, 404)
    post(client, x, ACCEPT, send(client, a, x))
    assert not book(x)["splits"] and not book(a)["splits"]


def test_settlements(client):
    a, b, h = pair(client, 9964)
    x = register(client, 9966)

    def uid():
        return str(uuid4())

    def book(user):
        return client.get(URL, headers=bearer(user)).json()["books"][0]

    one, two = book(a)["owner"], book(b)["owner"]
    rel = book(a)["relation"]
    ticket = {
        "author": one,
        "relation": rel,
        "operation": uid(),
        "label": "车票",
        "month": 202612,
        "cents": 12000,
        "ownPaid": 12000,
        "peerPaid": 0,
        "beneficiary": "both",
        "uses": [{"label": "旅行", "cents": 12000}],
    }
    post(client, a, URL, ticket)
    origin = {"relation": rel, "originalAuthor": one, "originalOperation": ticket["operation"]}
    split = dict(
        **origin,
        author=one,
        operation=uid(),
        linked=False,
        net=12000,
        ownReturned=0,
        mode="amount",
        first=7000,
        second=5000,
        tailFirst=True,
        firstShare=7000,
        secondShare=5000,
    )
    post(client, a, URL + "/splits", split)
    path = URL + "/settlements"
    pay = {
        "author": two,
        "relation": rel,
        "operation": uid(),
        "splitAuthor": one,
        "splitOperation": split["operation"],
        "paying": True,
        "cents": 5000,
    }
    receive = pay | {"author": one, "operation": uid(), "paying": False}
    for user in (x, a):
        post(client, user, path, pay, 404)
    for patch in [{"paying": False}, {"cents": 4999}]:
        post(client, b, path, pay | patch, 409)

    def submit(user, data):
        return client.post(path, json=data, headers=bearer(user)).status_code

    with ThreadPoolExecutor(3) as pool:
        assert list(pool.map(lambda _: submit(b, pay), range(3))) == [200] * 3
    assert book(a)["settlements"] == [pay]
    post(client, b, path, pay | {"operation": uid()}, 409)
    post(client, b, path, pay | {"paying": False}, 409)
    with ThreadPoolExecutor(2) as pool:
        assert sorted(pool.map(lambda _: submit(a, receive | {"operation": uid()}), range(2))) == [
            200,
            409,
        ]

    def travel():
        return post(
            client,
            a,
            URL + "/budget",
            {
                "author": one,
                "relation": rel,
                "operation": uid(),
                "month": 202612,
                "category": "旅行",
                "action": "view",
                "cents": 0,
                "creator": one,
                "target": rel,
                "label": "",
            },
        )["spent"]

    assert travel() == 12000
    assert len(book(b)["settlements"]) == 2
    other = ticket | {"author": two, "operation": uid(), "ownPaid": 0, "peerPaid": 12000}
    post(client, b, URL, other)
    assert travel() == 24000
    post(
        client,
        b,
        URL + "/reviews",
        {
            "author": two,
            "relation": rel,
            "operation": uid(),
            "mine": other["operation"],
            "peer": ticket["operation"],
            "same": True,
            "mineRefunded": 0,
            "peerRefunded": 0,
        },
    )
    post(client, b, path, pay)
    assert travel() == 12000
    joined = split | {
        "linked": True,
        "operation": uid(),
        "originalAuthor": two,
        "originalOperation": other["operation"],
        "first": 5000,
        "firstShare": 5000,
        "second": 7000,
        "secondShare": 7000,
    }
    post(client, a, URL + "/splits", joined)
    post(client, b, path, pay | {"operation": uid(), "splitOperation": joined["operation"]}, 409)
    post(client, a, URL + "/refunds", dict(**origin, author=one, operation=uid(), cents=12000))
    post(client, a, path, receive | {"splitOperation": joined["operation"], "paying": True}, 409)
    zero = joined | {
        "operation": uid(),
        "net": 0,
        "first": 0,
        "second": 0,
        "firstShare": 0,
        "secondShare": 0,
    }
    post(client, a, URL + "/splits", zero)
    back = receive | {"splitOperation": zero["operation"], "paying": True, "operation": uid()}
    got = pay | {"splitOperation": zero["operation"], "paying": False, "operation": uid()}
    with ThreadPoolExecutor(2) as pool:
        result = pool.submit(submit, b, got)
        assert submit(a, back) == result.result() == 200
    for user, data in [(a, back), (b, got), (b, pay)]:
        post(client, user, path, data)
    assert len(book(a)["settlements"]) == 4
    # An unconfirmed payment on another receipt must not create a reverse debt.
    fresh = ticket | {"operation": uid()}
    post(client, a, URL, fresh)
    fresh_split = split | {"originalOperation": fresh["operation"], "operation": uid()}
    post(client, a, URL + "/splits", fresh_split)
    pending = pay | {"operation": uid(), "splitOperation": fresh_split["operation"]}
    post(client, b, path, pending)
    post(
        client,
        a,
        URL + "/refunds",
        origin
        | {
            "originalOperation": fresh["operation"],
            "author": one,
            "operation": uid(),
            "cents": 12000,
        },
    )
    post(client, b, path, pending)
    post(
        client,
        a,
        path,
        receive | {"splitOperation": fresh_split["operation"], "operation": uid()},
        409,
    )
    post(
        client,
        a,
        URL + "/splits",
        zero
        | {
            "operation": uid(),
            "linked": False,
            "originalAuthor": one,
            "originalOperation": fresh["operation"],
            "ownReturned": 12000,
        },
        409,
    )
    assert len(book(a)["settlements"]) == 5
    assert travel() == 0
    post(
        client,
        a,
        "/v1/partnership",
        {"familyId": h["familyId"], "action": "end", "rosterVersion": 1},
    )
    post(client, b, path, got | {"operation": uid()}, 404)
    post(client, x, ACCEPT, send(client, a, x))
    assert not book(x)["settlements"] and not book(a)["settlements"]


def test_category_budget(client, engine):
    from sqlalchemy import text

    a, b, h = pair(client, 9970)
    x = register(client, 9972)

    def book(user):
        return client.get(URL, headers=bearer(user)).json()["books"][0]

    def uid():
        return str(uuid4())

    rel = book(a)["relation"]
    one, two = book(a)["owner"], book(b)["owner"]
    path = URL + "/budget"

    def data(action="view", cents=0, **patch):
        return {
            "author": one,
            "relation": rel,
            "operation": uid(),
            "month": 202612,
            "category": "日用品",
            "action": action,
            "cents": cents,
            "creator": one,
            "target": rel,
            "label": "洗衣液",
        } | patch

    def submit(*args, **kwargs):
        return post(client, a, path, data(*args, **kwargs))

    post(client, x, path, data(), 404)
    post(client, a, path, data(month=202613), 422)
    submit("limit", 30000)
    submit("threshold", 3500)
    wish = data("wish")
    state = post(client, a, path, wish)
    assert state["spent"] == state["reserved"] == 0 and state["available"] == 30000
    plan = data("reserve", 3000, target=wish["operation"])
    assert post(client, a, path, plan)["available"] == 27000
    payment = data("paid", 3600, target=plan["operation"])
    with ThreadPoolExecutor(4) as pool:
        replies = list(pool.map(lambda _: post(client, a, path, payment), range(4)))
    assert all(r["available"] == 26400 and r["reserved"] == 0 and r["alert"] for r in replies)
    with engine.connect() as conn:
        assert (
            conn.scalar(
                text(
                    "select count(*) from budget_events where relation=:rel and payload->>'action'='alert'"
                ),
                {"rel": rel},
            )
            == 1
        )
    assert len(book(a)["entries"]) == 1
    assert submit(month=202701)["spent"] == submit(category="旅行")["spent"] == 0
    assert post(client, a, path, payment)["alert"]
    post(client, a, path, payment | {"month": 202701}, 409)
    post(client, b, path, payment | {"author": two, "operation": uid()}, 409)
    peer = post(client, b, path, data(author=two))
    assert peer["threshold"] == 0 and not peer["alert"] and peer["spent"] == 3600
    assert not submit("ack")["alert"]
    assert not post(client, a, path, payment)["alert"]
    assert submit("received", target=plan["operation"])["available"] == 26400
    assert not submit()["deliveries"]
    later = data("reserve", 1200)
    post(client, a, path, later)
    assert submit("cancel", target=later["operation"])["available"] == 26400
    post(client, a, path, data("paid", 1200, target=later["operation"]), 409)
    post(
        client,
        b,
        URL + "/refunds",
        {
            "relation": rel,
            "author": two,
            "operation": uid(),
            "originalAuthor": one,
            "originalOperation": payment["operation"],
            "cents": 600,
        },
    )
    assert submit()["available"] == 27000
    post(client, a, path, data("transfer", 27001, label="旅行"), 409)
    assert submit()["familyLimit"] == submit()["limit"] == 30000
    assert not submit(category="旅行")["configured"]
    legacy = {
        "relation": rel,
        "author": one,
        "operation": uid(),
        "label": "旧单",
        "cents": 100,
        "ownPaid": 100,
        "peerPaid": 0,
        "beneficiary": "both",
        "uses": [{"label": "日用品", "cents": 70}, {"label": "旅行", "cents": 30}],
    }
    post(client, a, URL, legacy)
    state = submit()
    assert len(state["undated"]) == 1 and state["spent"] == 3000
    assert state["needsDate"]
    post(client, a, path, data("transfer", 1, label="旅行"), 409)
    submit("limit", 100, category="餐饮")
    assert not submit("transfer", 100, category="餐饮", label="交通")["needsDate"]
    assert submit(category="交通")["limit"] == 100
    assert submit("date", month=202611, target=legacy["operation"])["spent"] == 70
    assert submit(month=202611, category="旅行")["spent"] == 30
    post(client, a, URL, legacy)
    assert (
        next(e for e in book(a)["entries"] if e["operation"] == legacy["operation"])["month"]
        == 202611
    )
    assert not submit()["undated"]
    race = data("reserve", 200, month=202701)
    post(client, a, path, race)

    def compete(action):
        body = data(action, 200 if action == "paid" else 0, month=202701, target=race["operation"])
        return client.post(path, json=body, headers=bearer(a)).status_code

    with ThreadPoolExecutor(2) as pool:
        paid, cancel = pool.map(compete, ["paid", "cancel"])
    assert sorted([paid, cancel]) == [200, 409]
    january = submit(month=202701)
    assert january["reserved"] == 0 and january["spent"] == (200 if paid == 200 else 0)
    assert submit()["spent"] == 3000
    post(client, a, path, data("date", target=legacy["operation"]), 409)
    post(
        client,
        a,
        "/v1/partnership",
        {"familyId": h["familyId"], "action": "end", "rosterVersion": 1},
    )
    post(client, a, path, payment, 404)
    post(client, x, ACCEPT, send(client, a, x))
    new = book(a)
    state = submit(author=new["owner"], relation=new["relation"])
    assert state["limit"] == state["spent"] == state["threshold"] == 0


def test_transfer(client):
    a, b, h = pair(client, 9980)
    x = register(client, 9982)
    path = URL + "/budget"

    def book(user):
        return client.get(URL, headers=bearer(user)).json()["books"][0]

    def request(user, action="view", cents=0, category="日用品", label="", month=202612):
        info = book(user)
        return {
            "author": info["owner"],
            "relation": info["relation"],
            "operation": str(uuid4()),
            "month": month,
            "category": category,
            "action": action,
            "label": label,
            "cents": cents,
            "creator": info["owner"],
            "target": info["relation"],
        }

    def run(*args, **kwargs):
        return post(client, a, path, request(a, *args, **kwargs))

    assert not run()["configured"]
    run("limit", 11000)
    run("reserve", 3000, label="纸巾")
    run("limit", 9999992000, "旅行")
    before = book(a)
    move = request(a, "transfer", 8000, label="旅行")
    for changes in ({"label": "日用品"}, {"label": " 旅行"}, {"label": ""}, {"cents": 0}):
        post(client, a, path, move | changes, 422)
    post(client, x, path, move, 404)
    post(client, a, path, move, 409)
    assert run()["limit"] == 11000 and run(category="旅行")["limit"] == 9999992000
    run("limit", 9999991999, "旅行")
    post(client, a, path, move | {"month": 202701}, 409)
    peer = request(b, "transfer", 8000, label="旅行")
    with ThreadPoolExecutor(4) as pool:
        results = list(
            pool.map(
                lambda u: client.post(path, json=u[1], headers=bearer(u[0])).status_code,
                [(a, move), (b, peer)] * 2,
            )
        )
    assert results in ([200, 409] * 2, [409, 200] * 2)
    assert run()["available"] == 0 and run()["reserved"] == 3000
    assert run()["familyLimit"] == 9999999999 + 3000
    rejected = request(a, "transfer", 1, label="交通")
    post(client, a, path, rejected, 409)
    assert not run(category="交通")["configured"]
    assert run(category="旅行")["limit"] == 9999999999
    assert not run(category="旅行", month=202701)["configured"]
    assert book(a) == before
    run("limit", 8000, "旅行")
    empty = request(a, "transfer", 8000, "旅行", "日用品")
    for _ in range(2):
        state = post(client, a, path, empty)
        assert state["configured"] and state["limit"] == state["available"] == 0
    assert run(category="旅行")["configured"] and run()["limit"] == 11000
    post(client, a, path, empty | {"month": 202701}, 409)
    post(
        client,
        a,
        "/v1/partnership",
        {"familyId": h["familyId"], "action": "end", "rosterVersion": 1},
    )
    post(client, a, path, empty, 404)
    post(client, x, ACCEPT, send(client, a, x))
    assert not run()["configured"] and not run(category="旅行")["configured"]


def test_single_purchase(client, engine):
    from sqlalchemy import text

    a, b, home = pair(client, 9451)
    guest = register(client, 9453)
    outsider = register(client, 9454)
    with engine.begin() as conn:
        conn.execute(
            text("""insert into memberships(family_id,person_id,manages_roster)
            select :fid,person_id,false from people join accounts using(account_id)
            where public_id=:pid"""),
            {"fid": home["familyId"], "pid": guest["profile"]["yangyangId"]},
        )

    def view(u):
        return client.get(URL, headers=bearer(u)).json()

    book = view(a)["books"][0]
    target = view(a)["recipients"][0]
    assert target["yangyangId"] == guest["profile"]["yangyangId"]
    row = {
        "author": book["owner"],
        "relation": book["relation"],
        "operation": str(uuid4()),
        "label": "私人账户",
        "cents": 3456,
        "ownPaid": 3456,
        "peerPaid": 0,
        "beneficiary": "peer",
        "uses": [{"label": "私人用途", "cents": 3456}],
    }
    post(client, a, URL, row)
    post(client, a, URL, row | {"operation": str(uuid4()), "cents": 3456})
    share = {
        "author": row["author"],
        "relation": row["relation"],
        "operation": row["operation"],
        "member": target["member"],
        "version": 1,
    }
    url = URL + "/share"
    for u in (outsider, b, guest):
        post(client, u, url, share, 404)
    post(client, a, url, share | {"member": str(uuid4())}, 404)
    post(client, a, url, share | {"version": 3}, 409)
    assert not view(guest)["received"]

    def inbox():
        return client.get(URL + "/received", headers=bearer(guest)).json()

    budget = {
        "author": book["owner"],
        "relation": book["relation"],
        "operation": str(uuid4()),
        "month": 202612,
        "category": "旅行",
        "action": "limit",
        "label": "",
        "cents": 50000,
        "target": book["relation"],
        "creator": book["owner"],
    }
    assert post(client, a, URL + "/budget", budget)["familyLimit"] == 50000

    def change(v):
        return client.post(url, json=share | {"version": v}, headers=bearer(a)).status_code

    with ThreadPoolExecutor(4) as pool:
        assert list(pool.map(change, [1] * 4)) == [200] * 4
        data = view(guest)
        (item,) = data["received"]
        assert set(item) == {"receipt", "sender", "cents"} and item["cents"] == 3456
        assert data == {"books": [], "received": [item], "shares": [], "recipients": []}
        assert inbox() == {"received": [item]}
        post(client, guest, URL + "/budget", budget | {"action": "view"}, 404)
        assert not view(outsider)["received"]
        assert list(pool.map(change, [2] * 4)) == [200] * 4
        assert change(1) == 409 and not view(guest)["received"]
        assert inbox() == {"received": []}
        assert change(3) == 200
    with engine.begin() as conn:
        conn.execute(
            text("update memberships set member_ref=gen_random_uuid() where member_ref=:m"),
            {"m": target["member"]},
        )
    assert not view(guest)["received"] and change(3) == 404
    share["member"] = view(a)["recipients"][0]["member"]
    assert change(1) == 200
    post(
        client,
        b,
        "/v1/partnership",
        {"familyId": home["familyId"], "action": "end", "rosterVersion": 1},
    )
    assert not view(guest)["received"] and change(1) == 404
