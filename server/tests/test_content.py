from datetime import datetime, timedelta
from uuid import UUID, uuid4

import pytest
from sqlalchemy import select
from sqlalchemy.orm import Session

from mock_consent import record
from yangyang.family.content import Selection
from yangyang.family.models import Membership

from .support import bearer
from .test_admin import seed
from .test_parent_invitations import post

URL = "/v1/content"


def test_content(client, engine):
    a, b, x, _y, z = seed(client, engine, 8770)

    def rows(u):
        return client.get(URL, headers=bearer(u)).json()["items"]

    row = next(r for r in rows(a) if r["outgoing"] and r["name"] == b["profile"]["nickname"])
    body = {k: row[k] for k in ("familyId", "creator", "recipient")}

    def act(u, key, mode="use", status=200):
        return post(client, u, URL, body | {"key": key, "mode": mode}, status).get("result")

    keys = ["view", "react", "record", "edit", "download", "share", "export", "transfer"]
    prefix = URL + "/{familyId}/{creator}/{recipient}/".format(**body)

    def check_files(active=None):
        for path in ("original", "album/item", "export"):
            url = prefix + path
            for who in (x, z):
                assert client.get(url, headers=bearer(who)).status_code == 404
            response = client.get(url, headers=bearer(b))
            assert response.headers["cache-control"] == "no-store"
            if active == ("export" if path == "export" else "download"):
                assert response.status_code == 200
                assert "attachment" in response.headers["content-disposition"]
                if path == "export":
                    assert response.json() == {"title": "春日出游", "note": "看见白鹭", "likes": 1}
                else:
                    assert response.text == "原件 · 春日出游 · 湖边野餐"
            else:
                assert response.status_code == 404
                assert "湖边" not in response.text

    check_files()
    for k in keys:
        act(b, k, "allow", 404)
        act(a, k, "allow")
        check_files(k)
        for op in keys:
            ok = op == k
            result = act(b, op, status=200 if ok else 404)
            if ok and k == "view":
                assert result == "预览 · 春游"
            act(x, op, status=404)
            act(z, op, status=404)
        act(a, k, "deny")
        act(b, k, status=404)
        check_files()
    with Session(engine) as db:
        inbox = db.scalar(
            select(Membership.sample).where(Membership.member_ref == UUID(body["recipient"]))
        )
        assert inbox["share"] == "摘要 · 春日出游"
        assert inbox["transfer"] == "原件 · 春日出游 · 湖边野餐"
    for k in keys:
        act(a, k, "allow")
    act(a, "view", "deny")
    for k in keys[1:]:
        assert act(b, k)
    other = seed(client, engine, 8780)[0]
    for path in ("original", "album/item", "export"):
        assert client.get(prefix + path, headers=bearer(other)).status_code == 404
    post(
        client,
        a,
        URL,
        body | {"familyId": rows(other)[0]["familyId"], "key": "view", "mode": "allow"},
        404,
    )


def test_batch(client, engine):
    a, b, x, _, z = seed(client, engine, 8840)

    def rows(user):
        return client.get(URL, headers=bearer(user)).json()["items"]

    def item(user, asset):
        r = next(
            r for r in rows(a) if r["name"] == user["profile"]["nickname"] and r["asset"] == asset
        )
        return {k: r[k] for k in ("creator", "recipient", "familyId", "asset")}

    spring = item(b, "spring")
    group = item(b, "group")
    other = item(x, "group")

    def run(user, items, mode, status=200):
        return post(
            client, user, URL + "/batch", {"items": items, "key": key, "mode": mode}, status
        )

    def consent(person, approved):
        with Session(engine) as db, db.begin():
            record(db, Selection(**group), person, key, approved)

    key = "view"
    album = [{k: r[k] for k in spring} for r in rows(a) if r["album"] == "出游" and r["outgoing"]]
    assert len(album) == 6
    run(a, album, "allow")
    for user in (b, x):
        assert {r["asset"] for r in rows(user) if not r["outgoing"]} == {"spring", "group"}
        run(user, [item(user, "home")], "use", 404)
    run(a, album, "deny")
    for key in ("share", "export", "transfer"):
        run(a, [group], "approve", 422)
        run(b, [group], "approve", 422)
        consent("甲", True)
        run(a, [spring, group], "allow", 422)
        run(b, [spring], "use", 404)
        consent("乙", True)
        run(a, [group, other], "allow", 422)
        run(a, [spring, group], "allow")
        assert key in run(a, [group], "preview")["result"]
        run(b, [group], "use")
        run(z, [group], "use", 404)
        task = group | {"key": key, "revision": 0}
        post(client, b, URL + "/pending", task)
        consent("甲", False)
        post(client, b, URL + "/pending", task, 404)
        consent("甲", True)
        run(a, [group], "allow")
        post(client, b, URL + "/pending", task, 404)
        post(client, b, URL + "/pending", task | {"revision": 1})
        consent("甲", False)
        run(a, [group], "allow", 422)
        run(b, [group], "use", 404)
        run(b, [spring], "use")
        run(a, [spring], "deny")
        consent("乙", False)
        run(a, [group | {"familyId": str(UUID(int=1))}], "allow", 404)


@pytest.mark.parametrize("action", ["none", "expired", "withdraw", "legal", "permanent"])
@pytest.mark.parametrize("days", [7, 30])
def test_edit_record(client, engine, monkeypatch, days, action):
    a, b, x, _, _ = seed(
        client,
        engine,
        (6130 if days == 30 else 6230)
        - 5 * ["none", "expired", "withdraw", "legal", "permanent"].index(action),
    )

    def item(user, outgoing):
        rows = client.get(URL, headers=bearer(user)).json()["items"]
        return next(
            r
            for r in rows
            if r["outgoing"] == outgoing
            and r["asset"] == "spring"
            and r["name"] == (b if outgoing else a)["profile"]["nickname"]
        )

    row = item(a, True)
    pair = {k: row[k] for k in ("familyId", "creator", "recipient")}
    edit = pair | {
        "operation": str(uuid4()),
        "asset": "spring",
        "text": "虚构春游",
        "version": 0,
        "viewRevision": 0,
        "editRevision": 0,
    }

    def grant(key, mode="allow"):
        post(client, a, URL, pair | {"key": key, "mode": mode})

    grant("record")
    grant("view")
    post(client, b, URL + "/edit", edit, 404)
    grant("edit")
    for other in (x, a):
        post(client, other, URL + "/edit", edit, 404)
    post(client, b, URL + "/edit", edit)
    post(client, b, URL + "/edit", edit | {"text": "覆盖"}, 404)
    post(client, b, URL + "/edit", edit)
    edit["operation"] = str(uuid4())
    post(client, b, URL + "/edit", edit, 404)
    edit["version"] = 1
    grant("edit", "deny")
    post(client, b, URL + "/edit", edit, 404)
    grant("edit")
    post(client, b, URL + "/edit", edit, 404)
    for current in (item(a, True), item(b, False)):
        assert current["recordText"] == "虚构春游"
        assert current["recordVersion"] == 1
        assert all(current[k] == v for k, v in pair.items())
    grant("view", "deny")
    hidden = item(b, False)
    assert hidden["recordText"] == "" and hidden["recordVersion"] == 0
    delete = pair | {"asset": "spring", "version": 1, "localOnly": True, "viewRevision": 0}

    def remove(user, changes, code=404):
        post(client, user, URL + "/delete", delete | changes, code)

    delete["scope"] = ""
    remove(b, {})
    grant("view")
    third = next(
        r
        for r in client.get(URL, headers=bearer(a)).json()["items"]
        if r["creator"] == row["creator"]
        and r["name"] == x["profile"]["nickname"]
        and r["asset"] == "spring"
    )
    extra = pair | {"recipient": third["recipient"]}
    for key in ("view", "download", "edit", "share"):
        post(client, a, URL, extra | {"key": key, "mode": "allow"})
    delete["scope"] = item(a, True)["scope"]
    remove(b, {})
    remove(x, {"localOnly": False})
    remove(b, {"localOnly": False})
    remove(a, {"localOnly": False, "version": 0})
    remove(b, {"viewRevision": 1}, 200)
    assert item(a, True)["recordText"] == "虚构春游"
    post(client, b, URL + "/edit", edit | {"viewRevision": 1, "editRevision": 1}, 404)
    assert item(x, False)["recordText"] == "虚构春游"
    remove(a, {"localOnly": False})
    delete["scope"] = item(a, True)["scope"]
    if days == 7:
        delete["trashDays"] = 7
    remove(a, {"localOnly": False}, 200)
    for key in ("share", "download", "edit"):
        post(client, x, URL, extra | {"key": key, "mode": "use"}, 404)
    post(client, x, URL + "/edit", edit | extra, 404)
    assert (
        client.get(
            URL + "/{familyId}/{creator}/{recipient}/original".format(**extra), headers=bearer(x)
        ).status_code
        == 404
    )
    assert not client.get(URL, headers=bearer(x)).json()["trash"]
    saved = client.get(URL, headers=bearer(a)).json()
    assert saved["trash"][0]["version"] == 2
    assert any(r["creator"] == row["creator"] and r["asset"] == "home" for r in saved["items"])
    remove(a, {"localOnly": False})
    for user in (a, b):
        assert not any(
            all(r[k] == v for k, v in pair.items()) and r["asset"] == "spring"
            for r in client.get(URL, headers=bearer(user)).json()["items"]
        )
    restore = {k: pair[k] for k in ("familyId", "creator")} | {"asset": "spring", "version": 2}
    for user in (x, b):
        post(client, user, URL + "/restore", restore, 404)
    entry = saved["trash"][0]
    end = datetime.fromisoformat(entry["expires"])
    assert end - datetime.fromisoformat(entry["moved"]) == timedelta(days=days)

    class Clock(datetime):
        @classmethod
        def now(cls, tz=None):
            return end + timedelta(microseconds=offset)

    monkeypatch.setattr("yangyang.family.content.datetime", Clock)
    for offset in (0, 1):
        post(client, a, URL + "/restore", restore, 404)
    offset = 0 if action == "expired" else -1
    if action != "none":
        if action != "expired":
            request = restore | {"reason": action}
            post(client, b, URL + "/erase", request, 404)
            post(client, a, URL + "/erase", request, 200)
        result = client.get(URL, headers=bearer(a)).json()
        assert not result["trash"]
        assert any(r["asset"] == "group" for r in result["items"])
        assert not any(
            r["creator"] == pair["creator"] and r["asset"] == "spring" for r in result["items"]
        )
        offset = -1
        remove(a, {"localOnly": False})
        post(client, a, URL, pair | {"key": "view", "mode": "allow"}, 404)
        post(client, a, URL + "/restore", restore, 404)
        post(client, x, URL, extra | {"key": "view", "mode": "use"}, 404)
        post(client, b, URL + "/edit", edit, 404)
        pending = pair | {"asset": "spring", "key": "share", "revision": 0}
        post(client, b, URL + "/pending", pending, 404)
        with Session(engine) as db:
            sample = db.scalar(
                select(Membership.sample).where(Membership.member_ref == UUID(pair["creator"]))
            )
            assert "erased" in sample and "description" not in sample
        return
    post(client, a, URL + "/restore", restore, 200)
    post(client, a, URL + "/restore", restore, 404)
    assert item(a, True)["recordVersion"] == 3
    for key in ("view", "share", "download", "edit"):
        post(client, x, URL, extra | {"key": key, "mode": "use"}, 404)


@pytest.mark.parametrize("order", ["ios", "android", "race"])
def test_sync_edits(client, engine, order):
    from concurrent.futures import ThreadPoolExecutor

    from .support import credentials

    n = 9410 + 5 * ["ios", "android", "race"].index(order)
    a, b, *_ = seed(client, engine, n)
    second = client.post("/v1/sessions", json=credentials(n + 1) | {"device": "android"}).json()
    assert second["token"] != b["token"]
    target = client.get("/v1/devices", headers=bearer(second)).json()["here"]

    def read(user):
        rows = client.get(URL, headers=bearer(user)).json()["items"]
        return next(
            r
            for r in rows
            if r["outgoing"] and r["asset"] == "spring" and r["name"] == b["profile"]["nickname"]
        )

    baseline = read(a)
    pair = {k: baseline[k] for k in ("familyId", "creator", "recipient")}
    for key in ("view", "edit"):
        post(client, a, URL, pair | {"key": key, "mode": "allow"})
    edits = [
        pair
        | {
            "asset": "spring",
            "operation": str(uuid4()),
            "text": text,
            "version": 0,
            "viewRevision": 0,
            "editRevision": 0,
        }
        for text in ("散步", "看花")
    ]

    def submit(i):
        return client.post(URL + "/edit", headers=bearer([b, second][i]), json=edits[i]).status_code

    assert submit(1) == 409
    assert read(a)["recordVersion"] == 0
    post(
        client,
        b,
        "/v1/devices",
        {"password": credentials(n + 1)["password"], "code": target["code"], "recover": False},
    )

    if order != "race":
        assert submit(int(order == "android")) == 200
    with ThreadPoolExecutor(4) as pool:
        results = list(pool.map(submit, [0, 1] * 2))
    assert results in ([200, 404] * 2, [404, 200] * 2)
    i = results.index(200)
    assert read(a)["recordVersion"] == 1
    assert read(a)["recordText"] == edits[i]["text"]
    for device in (b, second):
        rows = client.get(URL, headers=bearer(device)).json()["items"]
        (row,) = [
            r for r in rows if r["asset"] == "spring" and all(r[k] == v for k, v in pair.items())
        ]
        assert row["recordText"] == edits[i]["text"] and row["recordVersion"] == 1
    with Session(engine) as db:
        sample = db.scalar(
            select(Membership.sample).where(Membership.member_ref == UUID(pair["recipient"]))
        )
        assert sum(key.startswith("operation:") for key in sample) == 1
    post(
        client,
        b,
        URL + "/edit",
        edits[i] | {"operation": str(uuid4()), "version": 1, "text": "更新"},
    )
    assert submit(i) == 200
    post(
        client,
        b,
        "/v1/devices/revoke",
        {"password": credentials(n + 1)["password"], "sessionId": target["sessionId"]},
    )
    post(client, second, URL + "/edit", edits[1] | {"operation": str(uuid4()), "version": 2}, 401)
    assert read(a)["recordVersion"] == 2 and read(a)["recordText"] == "更新"
    post(client, a, URL, pair | {"key": "edit", "mode": "deny"})
    assert submit(0) == 404


def test_sync_delete_owner_devices(client, engine):
    from .support import credentials

    n = 9580
    owner, *_ = seed(client, engine, n)
    other = client.post("/v1/sessions", json=credentials(n) | {"device": "android"}).json()
    target = client.get("/v1/devices", headers=bearer(other)).json()["here"]
    row = next(
        r
        for r in client.get(URL, headers=bearer(owner)).json()["items"]
        if r["outgoing"] and r["asset"] == "spring"
    )
    delete = {k: row[k] for k in ("familyId", "creator", "recipient", "scope", "asset")}
    delete.update(version=0, localOnly=False, viewRevision=0)
    post(client, other, URL + "/delete", delete, 409)
    post(client, owner, URL + "/delete", delete)
    marker = {k: row[k] for k in ("familyId", "creator", "asset")} | {"version": 1}
    post(client, other, URL + "/restore", marker, 409)
    erase = marker | {"reason": "permanent"}
    post(client, other, URL + "/erase", erase, 409)
    post(
        client,
        owner,
        "/v1/devices",
        {"password": credentials(n)["password"], "code": target["code"], "recover": False},
    )
    assert client.get(URL, headers=bearer(other)).json()["trash"][0]["version"] == 1
    post(client, other, URL + "/erase", erase)
    assert not client.get(URL, headers=bearer(owner)).json()["trash"]
    post(client, owner, URL + "/restore", marker, 404)
    post(client, other, URL + "/delete", delete, 404)
