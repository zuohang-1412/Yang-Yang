from .support import bearer
from .test_admin import seed
from .test_parent_invitations import post


def test_calendar(client, engine):
    a, b, x, _, z = seed(client, engine, 6480)

    def read(u, q=""):
        return post(client, u, "/v1/calendar/read", {"query": q})["items"]

    def me(u):
        return read(u)[0]["selfRef"]

    ref = me(a)
    body = {
        "owner": ref,
        "revision": 0,
        "books": "私密",
        "events": [
            {
                "key": "one",
                "book": "私密",
                "title": "牙科",
                "place": "门诊",
                "start": 1800000000000,
                "end": 1800003600000,
                "day": False,
                "first": 60,
                "second": 10,
                "guests": [{"ref": me(b)}],
            }
        ],
        "windows": [{"ref": me(x), "start": 1799999900000, "end": 1800000300000}],
    }

    def save(u, status=204):
        assert client.post("/v1/calendar/save", json=body, headers=bearer(u)).status_code == status

    body["books"] = "私密\n工作"
    body["events"].append(
        body["events"][0]
        | {
            "key": "two",
            "book": "工作",
            "title": "报告",
            "guests": [],
            "start": 1900000000000,
            "end": 1900003600000,
        }
    )
    save(z, 404)
    save(a)
    save(a)
    assert read(b, "牙科")[0]["events"][0]["place"] == "门诊"
    assert read(x, "牙科") == read(x, "无关") == read(x, "门诊")
    assert not read(x, "牙科")[0]["events"]
    assert read(x)[0]["slots"] == [{"ref": ref, "start": 1799999900000, "end": 1800000000000}]
    assert not read(z)
    assert len(read(a, "牙科")[0]["events"]) == 1
    body["events"][0]["title"] = "冲突"
    save(a, 409)
    body["events"][0]["title"] = "牙科"
    body["revision"] = 1
    body["events"][0]["start"] += 60000
    save(a)
    assert len(read(a)[0]["events"]) == 2 and read(a)[0]["windows"] == body["windows"]
    assert read(b)[0]["events"][0]["changed"]
    body.update(revision=2, windows=[])
    body["events"][0]["guests"] = []
    save(a)
    assert not read(b, "牙科")[0]["events"]
    assert not read(x)[0]["slots"]


def test_common_week(client, engine):
    from time import time

    from fastapi.testclient import TestClient

    a, b, x, _, z = seed(client, engine, 6490)
    second = TestClient(client.app)

    def home(u):
        return post(second if u == b else client, u, "/v1/calendar/read", {"query": ""})["items"][0]

    ra, rb, rx = [home(u)["selfRef"] for u in (a, b, x)]
    week = 604800000
    w = (int(time() * 1000) - 316800000) // week * week + 316800000 + week

    def call(u, action="check", **kw):
        body = {
            "owner": rb if u == b else ra,
            "peer": ra if u == b else rb,
            "monday": w,
            "zone": "Asia/Shanghai",
            "action": action,
            "revision": home(u)["revision"] if u != z else 0,
        }
        return post(second if u == b else client, u, "/v1/calendar/common", body | kw)

    pending = {"source": "", "saved": False, "confirmed": False, "slots": []}
    assert call(a) == call(z) == pending
    assert call(a, "allow")["saved"]
    assert call(b) == pending and not home(b)["slots"]
    assert call(b, "allow", monday=w + week)["saved"]
    assert call(a) == pending
    assert call(b, "allow")["saved"]
    assert call(a)["confirmed"] and call(b)["confirmed"]
    assert call(a, zone="UTC") == call(a, peer=rx) == call(a, monday=w + 1) == pending
    event = {
        "key": "x",
        "book": "b",
        "title": "secret",
        "place": "private",
        "day": False,
        "first": 0,
        "second": 0,
        "guests": [],
        "start": w + 82800000,
        "end": w + 90000000,
    }
    data = {
        "owner": rb,
        "books": "b",
        "revision": home(b)["revision"],
        "events": [event],
        "windows": [],
    }
    assert second.post("/v1/calendar/save", headers=bearer(b), json=data).status_code == 204
    assert call(a)["slots"] == [
        {"ref": ra, "start": w, "end": event["start"]},
        {"ref": ra, "start": event["end"], "end": w + week},
    ]
    from concurrent.futures import ThreadPoolExecutor
    from uuid import uuid4

    def proposal():
        return {
            "week": {
                "owner": ra,
                "peer": rb,
                "monday": w,
                "zone": "Asia/Shanghai",
                "action": "confirm",
                "revision": home(a)["revision"],
            },
            "source": call(a)["source"],
            "operation": str(uuid4()),
            "manual": False,
            "title": "private plan",
            "start": w,
            "end": w + 1800000,
        }

    def execute(payload, c=client, user=a):
        return post(c, user, "/v1/calendar/personal", payload)

    def status(payload):
        return execute(payload | {"week": payload["week"] | {"action": "status", "peer": ra}})

    old = proposal()
    before = home(a)
    assert not execute(old, user=z)["saved"]
    assert not execute(old | {"start": w - 1})["saved"]
    assert not execute(old | {"source": "stale"})["saved"]
    assert not execute(old | {"start": event["start"], "end": event["start"] + 1800000})["saved"]
    assert call(b, "revoke")["saved"]
    assert not execute(old)["saved"]
    assert call(b, "allow")["saved"]
    assert not execute(old)["saved"]
    assert home(a) == before
    late = proposal()
    assert not status(late)["saved"]
    assert not execute(late)["saved"]

    def probe(payload):
        return execute(payload | {"week": payload["week"] | {"action": "probe"}}, second)

    assert not probe(late)["confirmed"]
    first = proposal()
    assert probe(first)["source"] == "retry"
    assert not execute(first | {"title": "different"})["saved"]
    assert not probe(first | {"title": "different"})["confirmed"]
    assert probe(first)["source"] == "retry"
    other = home(b)
    with ThreadPoolExecutor(2) as pool:
        jobs = [pool.submit(execute, first, c) for c in (client, second)]
        assert all(j.result()["saved"] for j in jobs)
    assert probe(first)["saved"]
    assert status(first)["saved"]
    assert not execute(first | {"title": "different"})["saved"]
    assert not execute(first | {"start": w + 3600000, "end": w + 5400000})["saved"]
    assert execute(first)["saved"]
    assert not execute(first | {"operation": str(uuid4())})["saved"]
    assert home(b) == other
    current = home(a)
    assert current["revision"] == before["revision"] + 1
    assert current["grants"] == before["grants"]
    assert len(current["events"]) == 1 and not current["events"][0]["guests"]
    changed = proposal()
    data.update(revision=home(b)["revision"])
    data["events"][0]["title"] = "changed"
    assert second.post("/v1/calendar/save", headers=bearer(b), json=data).status_code == 204
    assert not execute(changed | {"start": w + 3600000, "end": w + 5400000})["saved"]
    assert home(a) == current
    assert call(b, "revoke")["saved"]
    assert call(b, "allow", revision=0) == pending
    assert call(a) == call(b) == pending
    assert home(b)["grants"] == [{"ref": ra, "start": w + week, "end": w + week * 2}]
    assert call(a, "allow", peer=rx)["saved"]
    assert call(a, "revoke", peer=rx)["saved"]
    assert [g["ref"] for g in home(a)["grants"]] == [rb]
    data.update(revision=home(b)["revision"], windows=[{"ref": ra, "start": w, "end": w + week}])
    assert second.post("/v1/calendar/save", headers=bearer(b), json=data).status_code == 204
    assert home(a)["slots"] and call(a) == pending
    manual = proposal() | {"manual": True, "start": w + 3600000, "end": w + 5400000}
    # Different operation numbers from the same revision cannot both append.
    with ThreadPoolExecutor(2) as pool:
        jobs = [
            pool.submit(execute, body, c)
            for body, c in ((manual, client), (manual | {"operation": str(uuid4())}, second))
        ]
        assert sorted(j.result()["saved"] for j in jobs) == [False, True]
    assert home(a)["events"][0] == current["events"][0]
    assert len(home(a)["events"]) == 2
    second.close()


def test_schedule_invitation(client, engine):
    from concurrent.futures import ThreadPoolExecutor

    from fastapi.testclient import TestClient

    a, b, x, *_ = seed(client, engine, 8531)

    def home(user):
        return post(client, user, "/v1/calendar/read", {"query": ""})["items"][0]

    from sqlalchemy import text

    refs = [home(u)["selfRef"] for u in (a, b, x)]
    with engine.begin() as conn:
        conn.execute(
            text(
                "UPDATE people SET nickname='同名' WHERE person_id IN (SELECT person_id FROM memberships WHERE member_ref IN (:b,:x))"
            ),
            {"b": refs[1], "x": refs[2]},
        )
    event = {
        "key": "meet",
        "book": "个人",
        "title": "散步",
        "place": "公园",
        "start": 1900000000000,
        "end": 1900001800000,
        "day": False,
        "first": 10,
        "second": 0,
        "guests": [],
    }
    edit = {"owner": refs[0], "revision": 0, "books": "个人", "events": [event], "windows": []}
    assert client.post("/v1/calendar/save", json=edit, headers=bearer(a)).status_code == 204

    def call(i, action="read", token="", status=200):
        with TestClient(client.app) as c:
            r = c.post(
                "/v1/calendar/invitations",
                headers=bearer((a, b, x)[i]),
                json={"owner": refs[i], "action": action, "token": token},
            )
            assert r.status_code in ((200, 409) if status is None else (status,)), r.text
            if status == 200:
                return r.json()["cards"]

    assert not call(1)
    card = next(c for c in call(0) if c["recipient"] == "同名 · " + b["profile"]["yangyangId"])
    call(0, "send", card["token"])
    assert not call(2)
    token = card["token"]
    call(0, "send", token)
    call(0, "accept", token)
    assert len(call(1)) == 1 and not home(b)["events"]
    call(2, "accept", token, 409)
    with ThreadPoolExecutor(2) as pool:
        list(pool.map(lambda _: call(1, "accept", token), range(2)))
    call(0, "withdraw", token)
    assert call(1)[0]["state"] == "accepted"
    assert len(home(b)["events"]) == len(home(a)["events"]) == 1
    assert not any(c["state"] == "preview" for c in call(1))

    def update(title):
        edit["revision"] += 1
        event["title"] = title
        assert client.post("/v1/calendar/save", json=edit, headers=bearer(a)).status_code == 204

    def send():
        key = next(
            c["token"]
            for c in call(0)
            if c["recipient"] == card["recipient"] and c["state"] == "preview"
        )
        call(0, "send", key)
        return key

    update("散步二")
    old = send()
    update("散步三")
    update("散步二")
    assert any(c["token"] == old and c["state"] == "expired" for c in call(0))
    call(1, "accept", old, 409)
    refused = send()
    call(1, "decline", refused)
    call(1, "accept", refused)
    assert len(home(b)["events"]) == 1
    update("散步四")
    withdrawn = send()
    call(0, "withdraw", withdrawn)
    assert withdrawn not in str(call(1))
    update("散步五")
    race = send()
    with ThreadPoolExecutor(2) as pool:
        accept = pool.submit(call, 1, "accept", race, None)
        revoke = pool.submit(call, 0, "withdraw", race)
        accept.result()
        revoke.result()
    state = next(c["state"] for c in call(0) if c["token"] == race)
    assert state in ("accepted", "withdrawn")
    assert len(home(b)["events"]) == 1 + (state == "accepted")

    update("散步六")
    old = send()
    with engine.begin() as conn:
        conn.execute(
            text(
                "UPDATE families SET roster_version=roster_version+1 WHERE family_id=(SELECT family_id FROM memberships WHERE member_ref=:ref)"
            ),
            {"ref": refs[0]},
        )
    call(1, "accept", old, 409)
    call(0, "send", old, 409)
    assert not call(2)
    assert old not in str(call(1))


def two_homes(client, engine, n, meal=False):
    from .support import credentials
    from .test_admin import draft, respond, send_elder, setup

    selected = []
    d = client.post("/v1/registrations", json=credentials(n) | {"nickname": "豆豆"}).json()

    def read(u, q=""):
        return post(client, u, "/v1/calendar/read", {"query": q})["items"]

    def write(u, h, title, guests, windows=None):
        body = {
            "owner": h["selfRef"],
            "revision": h["revision"],
            "books": "个人",
            "windows": windows or [],
            "events": [
                {
                    "key": "one",
                    "book": "个人",
                    "title": title,
                    "place": "私密小院" if title == "未授权聚餐" else "",
                    "start": 1800000000000,
                    "end": 1800003600000,
                    "day": False,
                    "first": 0,
                    "second": 0,
                    "guests": guests,
                }
            ],
        }
        assert client.post("/v1/calendar/save", json=body, headers=bearer(u)).status_code == 204

    for i, title in enumerate(["父家散步", "母家读书"]):
        a, b, _ = setup(client, engine, n + 1 + i * 2, combined=False)
        respond(client, d, send_elder(client, a, draft(client, a, d)))
        h = read(a)[0]
        ref = next(x["selfRef"] for x in read(d) if x["selfRef"] in {p["ref"] for p in h["people"]})
        write(a, h, title, [{"ref": ref}])
        other = read(b)[0]
        selected.append({"owner": ref, "ref": other["selfRef"]})
        write(
            b,
            other,
            "未授权聚餐",
            [],
            [{"ref": ref, "start": 1799996400000, "end": 1800007200000}] if meal and i == 1 else [],
        )
    if meal:
        return d, b, selected, lambda: write(b, read(b)[0], "未授权聚餐", [])
    write(d, read(d)[0], "本人跑步", [])

    def titles(q=""):
        return {e["title"] for x in read(d, q) for e in x["events"]}

    assert titles() == {"本人跑步", "父家散步", "母家读书"}
    assert not titles("聚餐")
    return lambda: write(a, read(a)[0], title, []), titles


def test_personal_calendars(client, engine):
    revoke, titles = two_homes(client, engine, 9830)
    revoke()
    assert titles() == {"本人跑步", "父家散步"}


def test_meal(client, engine):
    d, b, guests, revoke = two_homes(client, engine, 9850, True)

    def check(u=d, status=200):
        return post(
            client,
            u,
            "/v1/calendar/meal",
            {"guests": guests, "start": 1799998200000, "end": 1800005400000},
            status,
        )

    target = guests[1]["ref"]

    def slot(a, b):
        return {"ref": target, "start": a, "end": b}

    assert check() == {
        "allowed": [slot(1799998200000, 1800005400000)],
        "available": [slot(1799998200000, 1800000000000), slot(1800003600000, 1800005400000)],
    }
    for reply in [check(), post(client, d, "/v1/calendar/read", {"query": ""})]:
        assert "未授权聚餐" not in str(reply) and "私密小院" not in str(reply)
    check(b, 404)
    guests.reverse()
    guests[0]["ref"], guests[1]["ref"] = guests[1]["ref"], guests[0]["ref"]
    check(d, 404)
    guests[0]["ref"], guests[1]["ref"] = guests[1]["ref"], guests[0]["ref"]
    revoke()
    assert check() == {"allowed": [], "available": []}


def test_meal_invitation(client, engine):
    from sqlalchemy import text

    d, b, guests, _ = two_homes(client, engine, 9760, True)
    url = "/v1/calendar/meal-invite"
    body = dict(guests[1], start=2100000000000, token="")
    card = post(client, d, url, body)
    assert card["state"] == "preview" and "私密小院" not in str(card)
    inbox = {"owner": body["ref"], "action": "read", "token": ""}

    def received():
        return [
            c for c in post(client, b, "/v1/calendar/invitations", inbox)["cards"] if c["incoming"]
        ]

    assert not received()
    body.update(token=card["token"])
    post(client, b, url, body, 404)
    post(client, d, url, body | guests[0], 409)
    post(client, d, url, body | {"start": 2100003600000}, 409)
    for _ in range(2):
        assert post(client, d, url, body)["state"] == "pending"
    assert [c["token"] for c in received()] == [card["token"]]

    from .test_families import families

    for i, action in enumerate(("accept", "decline", "withdraw")):
        plan = body | {"start": body["start"] + 3600000 * (i + 1), "token": ""}
        plan["token"] = post(client, d, url, plan)["token"]
        post(client, d, url, plan)
        outgoing = action == "withdraw"
        box = post(
            client,
            d if outgoing else b,
            "/v1/calendar/invitations",
            {
                "owner": body["owner" if outgoing else "ref"],
                "action": action,
                "token": plan["token"],
            },
        )
        assert (
            next(c["state"] for c in box["cards"] if c["token"] == plan["token"])
            == {"accept": "accepted", "decline": "declined", "withdraw": "withdrawn"}[action]
        )
    h = families(client, b)[0]
    post(
        client,
        b,
        "/v1/partnership",
        {"familyId": h["familyId"], "rosterVersion": h["rosterVersion"], "action": "end"},
    )
    post(client, d, url, body, 409)
    post(client, d, url, body | {"token": ""}, 409)
    assert not received()
    other = body | guests[0] | {"token": ""}
    other["token"] = post(client, d, url, other)["token"]
    with engine.begin() as conn:
        conn.execute(
            text(
                "UPDATE partnerships SET second_stopped=now() WHERE family_id=(SELECT family_id FROM memberships WHERE member_ref=:r)"
            ),
            {"r": other["owner"]},
        )
    post(client, d, url, other, 409)
    post(client, d, url, other | {"token": ""}, 409)
    with engine.begin() as conn:
        conn.execute(
            text(
                "UPDATE partnerships SET second_stopped=NULL WHERE family_id=(SELECT family_id FROM memberships WHERE member_ref=:r)"
            ),
            {"r": other["owner"]},
        )
    with engine.begin() as conn:
        conn.execute(
            text("UPDATE memberships SET member_ref=gen_random_uuid() WHERE member_ref=:r"),
            {"r": other["ref"]},
        )
    post(client, d, url, other, 409)
    assert not received()
    with engine.begin() as conn:
        conn.execute(
            text("UPDATE memberships SET member_ref=gen_random_uuid() WHERE member_ref=:r"),
            {"r": body["owner"]},
        )
    post(client, d, url, body, 404)
