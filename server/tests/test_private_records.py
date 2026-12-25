import base64
import json
from hashlib import sha256
from uuid import uuid4

from .support import bearer, credentials, sample_video
from .test_child_registration import pair
from .test_families import families

ROOT = "/v1/me/records"


def test_records_are_private_across_family_and_available_on_a_second_device(client):
    a, b, _ = pair(client, 9320)
    headers = bearer(a)
    other = bearer(b)
    new_device = client.post("/v1/sessions", json=credentials(9320)).json()
    story = {"kind": "diary", "record": str(uuid4())}
    todo = {"kind": "todos", "record": str(uuid4())}
    photo = base64.b64encode(b"sample-photo").decode()
    data = {
        "author": a["profile"]["yangyangId"],
        "body": "散步",
        "photo": photo,
        "subject": "自己",
        "time": "2026-12-23T09:00:00",
        "date": False,
    }
    diary = story | {"version": 0, "payload": json.dumps(data)}
    task = todo | {
        "version": 0,
        "payload": json.dumps(
            {
                "title": "浇花",
                "due_ms": 0,
                "mine": 0,
                "peer": 0,
                "past": "",
                "deleted_ms": 0,
                "days": 30,
            }
        ),
    }

    def write(items, importing=False):
        return client.put(ROOT, headers=headers, json={"items": items, "importing": importing})

    def read(item, as_user=headers):
        return client.post(f"{ROOT}/read", headers=as_user, json=item)

    assert client.get(ROOT).status_code == 401
    assert write([diary, task], importing=True).status_code == 200
    saved = client.get(ROOT, headers=bearer(new_device)).json()["items"]
    assert len(saved) == 2
    assert all(row["version"] == 1 for row in saved)
    assert client.get(ROOT, headers=other).json() == {"items": []}
    assert read(story, other).status_code == 404
    assert read(todo, bearer(new_device)).json() == task | {"version": 1}
    assert json.loads(read(story).json()["payload"]) == data
    window = {"startMs": 1797984000000, "endMs": 1798070400000}
    dashboard = client.post(f"{ROOT}/overview", headers=bearer(new_device), json=window)
    assert dashboard.status_code == 200
    assert dashboard.json() == {
        "todayTasks": 1,
        "tasks": [{"record": todo["record"], "title": "浇花", "dueMs": 0, "past": ""}],
        "recent": [{"subject": "自己", "when": "2026-12-23T09:00:00", "appointment": False}],
    }
    assert client.post(f"{ROOT}/overview", headers=other, json=window).json() == {
        "todayTasks": 0,
        "tasks": [],
        "recent": [],
    }

    changed = diary | {"payload": json.dumps(data | {"body": "下雨"})}
    assert write([changed]).status_code == 409
    assert write([changed], importing=True).json()["items"][0]["version"] == 1
    assert write([changed | {"version": 1}]).json()["items"][0]["version"] == 2
    assert write([changed | {"version": 1}]).json()["items"][0]["version"] == 2
    assert write([diary | {"version": 2, "payload": ""}]).json()["items"][0]["deleted"]
    assert write([diary], importing=True).json()["items"][0]["deleted"]
    assert read(story).json()["payload"] == ""


def test_video_only_readable_after_verified_record_commit(client):
    a, b, _ = pair(client, 9330)
    headers = bearer(a)
    record = str(uuid4())
    raw = sample_video()
    digest = sha256(raw).hexdigest()
    key = {"record": record, "video": digest, "part": 0}
    entry = {
        "kind": "diary",
        "record": record,
        "version": 0,
        "payload": json.dumps(
            {
                "author": a["profile"]["yangyangId"],
                "body": "",
                "video": digest,
                "videoBytes": len(raw),
            }
        ),
    }

    def commit(item):
        return client.put(ROOT, headers=headers, json={"items": [item], "importing": False})

    for part, start in enumerate(range(0, len(raw), 131072)):
        data = base64.b64encode(raw[start : start + 131072]).decode()
        response = client.put(
            f"{ROOT}/video", headers=headers, json=key | {"part": part, "data": data}
        )
        assert response.status_code == 204
        if part == 0:
            assert commit(entry).json() == {"code": "video_incomplete"}
    assert client.post(f"{ROOT}/video", headers=headers, json=key).status_code == 404
    assert commit(entry).status_code == 200
    assert client.post(f"{ROOT}/video", headers=bearer(b), json=key).status_code == 404
    retrieved = client.post(f"{ROOT}/video", headers=headers, json=key).json()
    assert base64.b64decode(retrieved["data"]) == raw[:131072]
    assert commit(entry | {"version": 1, "payload": ""}).status_code == 200
    assert client.post(f"{ROOT}/video", headers=headers, json=key).status_code == 404


def test_first_avatar_import_preserves_the_account_choice(client):
    a, b, _ = pair(client, 9340)
    headers = bearer(a)
    url = "/v1/me/family-avatar"
    initialized = client.put(f"{url}/default", headers=headers, json={"avatar": "yuan"}).json()
    assert initialized["avatar"] == "yuan"
    assert client.put(url, headers=headers, json={"avatar": "dou"}).json()["avatar"] == "dou"
    assert (
        client.put(f"{url}/default", headers=headers, json={"avatar": "grandma"}).json()["avatar"]
        == "dou"
    )
    partner = next(m for m in families(client, b)[0]["members"] if m["relation"] == "partner")
    assert partner["avatar"] == "dou"
    assert "avatar" not in partner["profile"]
