from concurrent.futures import ThreadPoolExecutor
from time import sleep
from uuid import uuid4

import pytest
from sqlalchemy import text

from .test_care_grants import bootstrap, items, request_for
from .test_parent_invitations import post

URL = "/v1/enrollment"


def test_enrollment(client, engine):
    owner, partner, elder = bootstrap(client, engine, 8821)
    other, _, outsider = bootstrap(client, engine, 8831)
    a = request_for(client, owner, elder)
    b = request_for(client, other, outsider)
    child = items(client, owner, "/v1/managed-children")[0]
    data = {k: a[k] for k in ("requestId", "familyId", "childRef")}
    data.update(authorizationRef=child["authorizationRef"], kind="接种凭证", content="虚构第一剂")

    def send(user=owner, status=200, **changes):
        return post(client, user, URL, data | changes, status)

    for key in ("familyId", "childRef"):
        send(status=403, **{key: b[key]})
    send(status=403, authorizationRef=str(uuid4()))
    send()
    send()
    send(status=409, content="替换")
    for kind, value in [("截止日", "2027-01-02"), ("应交材料", "表格"), ("体检", "体检原文")]:
        send(requestId=str(uuid4()), kind=kind, content=value)
    assert len(items(client, owner, URL)) == 4
    assert not items(client, elder, URL)
    share = {"action": "share", "revision": 1, "recipientRef": a["recipientRef"]}
    send(status=403, **(share | {"recipientRef": b["recipientRef"]}))
    for user in (partner, other, outsider, elder):
        send(user, 403, **share)
    send(**share)
    send(status=409, **share)
    assert [x["content"] for x in items(client, elder, URL)] == ["虚构第一剂"]
    assert not items(client, elder, "/v1/pickups")
    assert not items(client, outsider, URL)
    send(action="revoke", revision=2)
    assert not items(client, elder, URL)
    send(status=409, **share)
    send(**(share | {"revision": 3}))
    with engine.begin() as conn:
        conn.execute(
            text("update child_managers set ends_at=now() where authorization_ref=:ref"),
            {"ref": child["authorizationRef"]},
        )
    for user in (owner, elder):
        assert not items(client, user, URL)
    send(status=403)
    send(status=403, **share)


def test_pickup_does_not_grant_enrollment(client, engine):
    owner, _, elder = bootstrap(client, engine, 8851)
    a = request_for(client, owner, elder)
    base = {k: a[k] for k in ("requestId", "familyId", "childRef")}
    post(
        client,
        owner,
        "/v1/pickups",
        base | {"recipientRef": a["recipientRef"], "at": a["endsAt"], "place": "虚构园"},
    )
    post(
        client,
        elder,
        "/v1/pickups",
        {"requestId": a["requestId"], "action": "accept", "revision": 1},
    )
    base["authorizationRef"] = items(client, owner, "/v1/managed-children")[0]["authorizationRef"]
    post(client, owner, URL, base | {"kind": "体检", "content": "单项甲"})
    for kind, value in [("截止日", "2027-02-01"), ("应交材料", "秘密乙"), ("接种凭证", "秘密丙")]:
        row = base | {"requestId": str(uuid4()), "kind": kind, "content": value}
        post(client, owner, URL, row)
        if kind != "接种凭证":
            post(
                client,
                owner,
                URL,
                row | {"action": "share", "recipientRef": a["recipientRef"], "revision": 1},
                403,
            )
    assert not items(client, elder, URL)
    post(
        client,
        owner,
        URL,
        base | {"action": "share", "recipientRef": a["recipientRef"], "revision": 1},
    )
    result = items(client, elder, URL)
    assert len(result) == 1 and result[0]["content"] == "单项甲"
    assert not result[0]["authorizationRef"]
    assert all(v not in str(result) for v in ("秘密", "2027-02-01", base["authorizationRef"]))


def test_png(client, engine):
    import base64
    from io import BytesIO

    from PIL import Image

    owner, _, elder = bootstrap(client, engine, 8861)
    a = request_for(client, owner, elder)
    base = {k: a[k] for k in ("requestId", "familyId", "childRef")}
    base["authorizationRef"] = items(client, owner, "/v1/managed-children")[0]["authorizationRef"]
    raw = BytesIO()
    image = Image.new("RGB", (80, 32), "blue")
    image.putpixel((9, 6), (123, 45, 67))
    image.save(raw, "PNG")
    content = "data:image/png;base64," + base64.b64encode(raw.getvalue()).decode()
    post(client, owner, URL, base | {"kind": "体检", "content": content[:-8]}, 409)
    post(client, owner, URL, base | {"kind": "体检", "content": content})
    post(
        client,
        owner,
        URL,
        base | {"action": "share", "recipientRef": a["recipientRef"], "revision": 1},
    )
    received = items(client, elder, URL)[0]["content"]
    restored = Image.open(BytesIO(base64.b64decode(received.split(",")[1])))
    assert restored.convert("RGB").tobytes() == image.tobytes()


@pytest.mark.parametrize("session", [True, False])
def test_lock_expiry(client, engine, session):
    owner, _, elder = bootstrap(client, engine, 8871 if session else 8881)
    a = request_for(client, owner, elder)
    base = {k: a[k] for k in ("requestId", "familyId", "childRef")}
    base["authorizationRef"] = items(client, owner, "/v1/managed-children")[0]["authorizationRef"]
    post(client, owner, URL, base | {"kind": "接种凭证", "content": "虚构"})
    with engine.begin() as conn:
        if session:
            conn.execute(
                text(
                    "update device_sessions set expires_at=clock_timestamp()+interval '1 second' where account_id=(select owner from enrollment where id=:id)"
                ),
                {"id": a["requestId"]},
            )
        else:
            conn.execute(
                text(
                    "update child_managers set ends_at=clock_timestamp()+interval '1 second' where authorization_ref=:ref"
                ),
                {"ref": base["authorizationRef"]},
            )
    with ThreadPoolExecutor() as pool:
        with engine.begin() as conn:
            conn.execute(
                text(
                    "select * from elder_links where child_id=(select child from enrollment where id=:id) for update"
                ),
                {"id": a["requestId"]},
            )
            future = pool.submit(
                post,
                client,
                owner,
                URL,
                base | {"action": "share", "recipientRef": a["recipientRef"], "revision": 1},
                403,
            )
            for _ in range(60):
                conn.execute(text("select pg_stat_clear_snapshot()"))
                if future.done():
                    future.result()
                if conn.scalar(
                    text(
                        "select exists(select 1 from pg_stat_activity where pg_backend_pid()=any(pg_blocking_pids(pid)))"
                    )
                ):
                    break
                sleep(0.01)
            else:
                raise AssertionError("未观察到锁等待")
            sleep(1.1)
        future.result()
    with engine.begin() as conn:
        assert (
            conn.scalar(
                text("select revision from enrollment where id=:id"), {"id": a["requestId"]}
            )
            == 1
        )
