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
