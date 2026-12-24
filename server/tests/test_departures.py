from concurrent.futures import ThreadPoolExecutor
from time import time
from uuid import uuid4

from sqlalchemy import text

from .support import bearer
from .test_admin import seed
from .test_parent_invitations import post


def test_departures(client, engine, monkeypatch):
    a, b, x, _, z = seed(client, engine, 9820)

    def call(u, path, data, status=200):
        return post(client, u, "/v1/calendar/" + path, data, status)

    def ref(u):
        return call(u, "read", {"query": ""})["items"][0]["selfRef"]

    ra, rb, rx = map(ref, (a, b, x))
    draft = {
        "owner": ra,
        "recipient": rb,
        "start": int(time() * 1000) + 600000,
        "place": "北门",
        "nonce": str(uuid4()),
        "token": "",
    }

    def tasks(u, action="read", token="", status=200):
        return call(u, "departures", {"owner": ref(u), "action": action, "token": token}, status)

    def preview():
        draft["nonce"] = str(uuid4())
        return call(a, "departure", draft)["token"]

    def send(token):
        return call(a, "departure", draft | {"token": token})

    for key in ("report", "attachment", "notes", "stage", "reason", "eventId"):
        assert call(a, "departure", draft | {key: "私人"}, 422) == {"code": "invalid_input"}
    call(z, "departure", draft, 404)
    k = preview()
    assert not tasks(b)["cards"]
    call(a, "departure", draft | {"token": k, "place": "南门"}, 409)
    with ThreadPoolExecutor(2) as pool:
        results = list(pool.map(send, [k, k]))
        assert results[0] == results[1] and results[0]["state"] == "pending"
    assert len(tasks(b)["cards"]) == 1 and not tasks(x)["cards"]
    tasks(x, "accept", k, 409)
    tasks(a, "accept", k, 409)
    tasks(b, "accept", k)
    stale = preview()
    with engine.begin() as c:
        c.execute(
            text(
                "update families set roster_version=roster_version+1, name='新家' where family_id=(select family_id from memberships where member_ref=:ref)"
            ),
            {"ref": rx},
        )
    call(a, "departure", draft | {"token": stale}, 409)
    assert tasks(a)["cards"][0]["state"] == "accepted"
    assert not call(b, "read", {"query": "北门"})["items"][0]["events"]
    tasks(b, "cancel", k)
    assert "北门" not in str(tasks(a))
    for u, action in [(a, "withdraw"), (b, "decline")]:
        k = preview()
        send(k)
        tasks(u, action, k)
        assert not send(k)["place"]
        assert "北门" not in str(tasks(b))
    k = preview()
    send(k)

    def race(args):
        u, owner, action = args
        return client.post(
            "/v1/calendar/departures",
            headers=bearer(u),
            json={"owner": owner, "action": action, "token": k},
        ).status_code

    with ThreadPoolExecutor(2) as pool:
        assert sorted(pool.map(race, [(a, ra, "withdraw"), (b, rb, "accept")])) == [200, 409]
    # Confirming one change must leave unrelated invitations intact.
    tokens = []
    for i in range(3):
        draft["start"] += 1000
        draft["place"] = f"集合点{i}"
        k = preview()
        send(k)
        tokens.append(k)
    keep, withdraw, cancel = tokens
    tasks(b, "accept", keep)
    tasks(b, "accept", cancel)
    tasks(a, "cancel", withdraw, 409)
    tasks(a, "withdraw", cancel, 409)
    tasks(x, "cancel", cancel, 409)
    with ThreadPoolExecutor(2) as pool:
        assert sorted(pool.map(race, [(a, ra, "cancel"), (a, ra, "cancel")])) == [200, 409]
    tasks(a, "withdraw", withdraw)
    for user in (a, b):
        cards = {c["token"]: c for c in tasks(user)["cards"]}
        assert cards[keep]["state"] == "accepted" and cards[keep]["place"] == "集合点0"
        for token, state in [(withdraw, "withdrawn"), (cancel, "cancelled")]:
            card = cards[token]
            assert card["state"] == state and not card["place"] and not card["start"]
            assert set(card) == {"peer", "incoming", "state", "place", "token", "start"}
    assert not tasks(x)["cards"]
    assert "集合点" not in str(call(b, "read", {"query": "集合点"}))
    draft["start"] += 1000
    k = preview()
    send(k)
    monkeypatch.setattr("yangyang.family.calendar.time", lambda: draft["start"] / 1000 + 1)
    tasks(b, "accept", k, 409)
    assert next(c for c in tasks(b)["cards"] if c["token"] == k)["place"] == ""
    with engine.begin() as c:
        c.execute(
            text(
                "update partnerships set first_stopped=now() where family_id=(select family_id from memberships where member_ref=:ref)"
            ),
            {"ref": ra},
        )
    tasks(b, status=409)
    tasks(a, "cancel", keep, 409)
