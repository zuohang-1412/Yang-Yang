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
    first = proposal()
    other = home(b)
    with ThreadPoolExecutor(2) as pool:
        jobs = [pool.submit(execute, first, c) for c in (client, second)]
        assert all(j.result()["saved"] for j in jobs)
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
