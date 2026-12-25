import json
from datetime import UTC, datetime, timedelta
from uuid import uuid4

from .support import bearer, credentials
from .test_child_registration import pair


def letter_date(offset):
    timestamp = datetime.now(UTC).replace(hour=0, minute=0, second=0, microsecond=0)
    timestamp += timedelta(days=offset)
    return {"day": timestamp.date().isoformat(), "opensMs": int(timestamp.timestamp() * 1000)}


def test_legacy_letters_migrate_once_stay_sealed_and_keep_account_isolation(client):
    a, b, _ = pair(client, 9380)
    owner, other = bearer(a), bearer(b)
    replica = bearer(client.post("/v1/sessions", json=credentials(9380)).json())
    future = {
        "letter": str(uuid4()),
        "state": "sealed",
        "body": "测试信件",
        **letter_date(2),
    }
    due = future | {"letter": str(uuid4()), **letter_date(-1)}
    body = {"items": [future, due]}
    path = "/v1/me/letters"
    assert client.post(path + "/import", headers=owner, json=body).status_code == 204
    assert client.post(path + "/import", headers=owner, json=body).status_code == 204
    listed = client.get(path, headers=replica).json()["items"]
    assert len(listed) == 2
    assert all("body" not in item for item in listed)
    assert client.get(path, headers=other).json() == {"items": []}

    def act(item, action, as_user=owner, version=1, **values):
        return client.post(
            path,
            headers=as_user,
            json={
                "letter": item["letter"],
                "action": action,
                "version": version,
                "day": "",
                "opensMs": 0,
                "body": "",
                **values,
            },
        )

    assert act(future, "open").json() == {"code": "letter_not_due"}
    assert act(due, "open", other).status_code == 404
    assert act(due, "open", replica).json()["body"] == "测试信件"
    assert act(future, "reschedule", **letter_date(4)).json()["item"]["version"] == 2
    assert act(future, "withdraw").status_code == 409
    assert act(future, "withdraw", version=2).json()["item"]["state"] == "withdrawn"
    assert client.post(path + "/import", headers=owner, json=body).status_code == 204
    assert act(future, "open", version=3).status_code == 409
    assert client.get(path, headers=replica).json()["items"][0]["state"] == "withdrawn"
    new = {"letter": str(uuid4())}
    assert act(new, "seal", version=0, body="新增测试", **letter_date(3)).status_code == 200
    assert act(new, "seal", version=0, body="新增测试", **letter_date(3)).status_code == 200
    assert len(client.get(path, headers=replica).json()["items"]) == 3


def test_anniversaries_import_without_resurrecting_deleted_items(client):
    a, b, _ = pair(client, 9390)
    owner, other = bearer(a), bearer(b)
    replica = bearer(client.post("/v1/sessions", json=credentials(9390)).json())
    path = "/v1/me/anniversaries"
    first = {"id": str(uuid4()), "title": "测试纪念日", "date": "2020-03-23", "lead": 7}
    second = first | {"id": str(uuid4()), "title": "另一件事"}
    empty = {"past": {}, "seen": [], "extra": []}
    legacy = empty | {"extra": [first]}
    imported = client.post(
        path + "/import",
        headers=owner,
        json={
            "version": 0,
            "payload": json.dumps(legacy),
        },
    ).json()
    assert imported["version"] == 1
    assert json.loads(client.get(path, headers=replica).json()["payload"]) == legacy
    assert json.loads(client.get(path, headers=other).json()["payload"]) == empty
    assert (
        client.put(
            path,
            headers=replica,
            json={
                "version": 1,
                "payload": json.dumps(empty),
            },
        ).json()["version"]
        == 2
    )
    stale = client.put(
        path,
        headers=owner,
        json={
            "version": 1,
            "payload": json.dumps(legacy),
        },
    )
    assert stale.status_code == 409
    migrated = client.post(
        path + "/import",
        headers=owner,
        json={
            "version": 0,
            "payload": json.dumps(empty | {"extra": [first, second]}),
        },
    ).json()
    assert json.loads(migrated["payload"])["extra"] == [second]


def test_drafts_are_private_and_old_clients_cannot_drop_them(client):
    a, b, _ = pair(client, 9400)
    owner, other = bearer(a), bearer(b)
    path = "/v1/me/records"
    key = {"kind": "diary", "record": str(uuid4())}
    fields = {"author": a["profile"]["yangyangId"], "body": "已保存的测试记录"}
    entry = key | {"version": 0, "payload": json.dumps(fields | {"_privateDraft": "私人草稿"})}

    def write(item):
        return client.put(path, headers=owner, json={"items": [item], "importing": False})

    assert write(entry).status_code == 200
    assert client.post(path + "/read", headers=other, json=key).status_code == 404
    assert (
        write(entry | {"version": 1, "payload": json.dumps(fields | {"body": "更新"})}).status_code
        == 200
    )
    stored = client.post(path + "/read", headers=owner, json=key).json()
    assert json.loads(stored["payload"])["_privateDraft"] == "私人草稿"
    assert (
        write(
            entry
            | {
                "version": stored["version"],
                "payload": json.dumps(fields | {"_privateDraft": None}),
            }
        ).status_code
        == 200
    )
    assert (
        json.loads(client.post(path + "/read", headers=owner, json=key).json()["payload"])[
            "_privateDraft"
        ]
        is None
    )
