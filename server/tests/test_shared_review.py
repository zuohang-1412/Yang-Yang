from concurrent.futures import ThreadPoolExecutor
from uuid import uuid4

from .support import bearer
from .test_child_registration import pair
from .test_families import ACCEPT, send
from .test_invitations import register
from .test_parent_invitations import post

URL = "/v1/expenses"


def test_shared_review(client):
    a, b, h = pair(client, 8370)
    x = register(client, 8372)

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
    post(client, b, path, pay)
    tasks = "/v1/assignments"
    review = tasks + "/review"

    def get(user):
        return client.get(review, headers=bearer(user)).json()["groups"]

    ref = client.get(tasks, headers=bearer(a)).json()["people"][0]["ref"]
    request = post(client, a, tasks, {"recipient": ref, "title": "领教材", "todo": uid()})["items"][
        0
    ]["requestId"]
    course = {"relation": rel, "action": "courses", "item": rel, "revision": 0, "count": 8}
    post(client, a, review, course)
    assert get(b)[0]["remaining"] == ""
    post(client, b, review, dict(course, count=5))
    offer = {"relation": rel, "action": "offer", "item": request, "revision": 0}
    post(client, a, review, offer, 409)
    post(
        client,
        a,
        "/v1/partnership",
        {"familyId": h["familyId"], "action": "end", "rosterVersion": 1},
    )
    post(client, a, review, offer)
    post(client, a, review, offer)
    accept = dict(offer, action="accept", revision=1)
    post(client, x, review, accept, 409)
    post(client, a, review, accept, 409)
    post(client, b, review, dict(accept, action="reject"))
    post(client, b, review, accept, 409)
    post(client, a, review, dict(offer, revision=2))

    def race(action):
        return client.post(
            review, headers=bearer(b), json=dict(accept, action=action, revision=3)
        ).status_code

    with ThreadPoolExecutor(2) as pool:
        assert sorted(pool.map(race, ["accept", "reject"])) == [200, 409]

    def selected(user, received):
        return next(
            r
            for g in get(user)
            if g["relation"] == rel
            for r in g["items"]
            if r["item"] == request and r["received"] == received
        )

    result = selected(a, False)
    assert result["revision"] == 4
    if result["state"] == "rejected":
        post(client, a, review, dict(offer, revision=4))
        post(client, b, review, dict(accept, revision=5))
    row = selected(b, True)
    assert row["state"] == "accepted"
    post(client, b, review, dict(accept, action="reject", revision=row["revision"] - 1), 409)
    post(client, b, review, dict(offer, action="finish", revision=row["revision"]))
    post(client, b, review, dict(offer, action="keep"))
    assert get(b)[0]["remaining"] == "5"
    post(client, b, review, dict(offer, action="cancel", revision=1))
    assert get(b)[0]["remaining"] == "5"
    post(client, a, path, dict(pay, author=one, operation=uid(), paying=False), 404)
    post(client, a, review, dict(course, count=0), 409)
    assert get(a)[0]["remaining"] == "8"
    assert book(a)["settlements"] == [pay] and not book(a)["active"]
    post(client, a, URL, dict(ticket, operation=uid()), 404)
    post(client, x, ACCEPT, send(client, a, x))
    assert all(g["relation"] != rel for g in get(x))


def test_review_stop_and_repair(client):
    from .test_leave import change, end, preview

    a, b, h = pair(client, 8380)
    url = "/v1/assignments"
    review = url + "/review"

    def groups():
        return client.get(review, headers=bearer(a)).json()["groups"]

    rel = groups()[0]["relation"]
    ref = client.get(url, headers=bearer(a)).json()["people"][0]["ref"]
    body = {"recipient": ref, "title": "撤回前的事项", "todo": str(uuid4())}
    original = client.get(URL, headers=bearer(a)).json()["books"][0]
    ticket = {
        "author": original["owner"],
        "relation": rel,
        "operation": str(uuid4()),
        "label": "文具",
        "cents": 800,
        "ownPaid": 800,
        "peerPaid": 0,
        "beneficiary": "both",
        "uses": [{"label": "文具", "cents": 800}],
    }
    post(client, a, URL, ticket)
    row = post(client, a, url, body)["items"][0]
    assert groups()[0]["items"]
    post(
        client,
        b,
        "/v1/partnership",
        {"action": "stop", "familyId": h["familyId"], "rosterVersion": 1},
    )
    assert not groups()[0]["items"]
    end(client, a)
    assert not groups()[0]["items"]
    old = {"relation": rel, "action": "offer", "item": row["requestId"], "revision": 0}
    post(client, a, review, old, 409)
    change(client, b, "leave", preview(client, b)["target"])
    assert not groups()
    post(client, b, ACCEPT, send(client, a, b))
    assert groups()[0]["relation"] != rel and not groups()[0]["items"]
    post(client, a, review, old, 409)
    post(client, a, url, body, 404)
    post(client, a, URL, ticket | {"operation": str(uuid4())}, 404)
    books = client.get(URL, headers=bearer(a)).json()["books"]
    old_book = next(book for book in books if book["relation"] == rel)
    assert not old_book["active"] and old_book["entries"] == [ticket | {"month": 0}]
    assert all(not book["entries"] for book in books if book["active"])


def test_keep_withdraw_and_complete(client):
    from .test_leave import end

    a, b, _ = pair(client, 8384)
    url = "/v1/assignments"
    review = url + "/review"
    ref = client.get(url, headers=bearer(a)).json()["people"][0]["ref"]
    task = post(client, a, url, {"recipient": ref, "title": "交作业", "todo": str(uuid4())})[
        "items"
    ][0]
    end(client, b)
    rel = client.get(review, headers=bearer(b)).json()["groups"][0]["relation"]

    def act(user, action, revision, status=200):
        return post(
            client,
            user,
            review,
            {"action": action, "revision": revision, "item": task["requestId"], "relation": rel},
            status,
        )

    act(a, "keep", 0)
    act(a, "offer", 1)
    act(a, "withdraw", 2)
    act(b, "accept", 2, 409)
    act(a, "offer", 3)
    act(b, "accept", 4)
    act(b, "reject", 4, 409)
    act(a, "withdraw", 4, 409)
    act(b, "finish", 5)
    act(b, "keep", 0)
    result = act(b, "done", 1)
    assert {r["state"] for r in result["groups"][0]["items"]} == {"done", "finished"}
