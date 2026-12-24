from concurrent.futures import ThreadPoolExecutor
from uuid import UUID, uuid4

from sqlalchemy import select
from sqlalchemy.orm import Session

from yangyang.family.models import GiftCopy, Membership
from yangyang.identity.models import Account, CloudSample

from .support import bearer
from .test_child_registration import pair
from .test_parent_invitations import post

URL = "/v1/service-exit"


def test_exit(client, engine):
    a, b, _ = pair(client, 3274)
    row = next(
        r for r in client.get("/v1/content", headers=bearer(a)).json()["items"] if r["outgoing"]
    )
    action = {k: row[k] for k in ("familyId", "creator", "recipient")}
    with Session(engine) as db:
        creator = db.scalar(select(Membership).where(Membership.member_ref == UUID(row["creator"])))
        viewer = db.scalar(
            select(Membership).where(Membership.member_ref == UUID(row["recipient"]))
        )
        viewer.manages_roster = True
        ref = row["recipient"]
        creator.sample = {
            "title": "秘密标题",
            ref: ["view", "download"],
            "group": {ref: ["export"], "title": "未批准", "approvals:" + ref: ["甲export"]},
        }
        for u, text in ((a, "别人的私人文件"), (b, "本人的隔离文件")):
            account = db.scalar(
                select(Account).where(Account.public_id == u["profile"]["yangyangId"])
            )
            db.add(
                CloudSample(
                    owner=account.account_id,
                    sample=1,
                    content=text,
                    size_bytes=len(text.encode()),
                    held=True,
                )
            )
        db.commit()

    def query(section="family", stamp="", item="", status=200, user=b):
        return post(client, user, URL, {"section": section, "stamp": stamp, "item": item}, status)

    assert client.post(URL, json={}).status_code == 401
    post(
        client,
        b,
        "/v1/me/quota/capacity",
        {
            "owner": b["profile"]["yangyangId"],
            "receipt": str(uuid4()),
            "number": 1,
            "extra": 200,
            "months": 1,
            "cents": 900,
        },
    )
    personal = query("personal")
    assert len(personal["entries"]) == 2
    assert query("personal", personal["stamp"], "cloud-1")["body"] == "本人的隔离文件"
    query("personal", personal["stamp"], "cloud-1", 409, a)
    before = query()
    assert len(before["entries"]) == 2 and "秘密标题" not in str(before)
    for entry in before["entries"]:
        assert "秘密标题" not in query("family", before["stamp"], entry["item"])["body"]

    def grant(mode):
        post(client, a, "/v1/content", action | {"key": "export", "mode": mode})

    grant("allow")
    plan = query()
    assert len(plan["entries"]) == 3
    item = next(e["item"] for e in plan["entries"] if e["kind"] == "获准导出")

    def fetch(_):
        return query("family", plan["stamp"], item)["body"]

    with ThreadPoolExecutor(4) as pool:
        copies = list(pool.map(fetch, range(8)))
    assert len(set(copies)) == 1 and "秘密标题" in copies[0]
    grant("deny")
    query("family", plan["stamp"], item, 409)
    query("family", plan["stamp"], "", 409)
    grant("allow")
    query("family", plan["stamp"], "", 409)


def test_gift_and_books(client, engine):
    from datetime import UTC, datetime

    a, b, _ = pair(client, 3276)
    for user, label in [(a, "自己的车票"), (b, "家人车票")]:
        book = client.get("/v1/expenses", headers=bearer(user)).json()["books"][0]
        post(
            client,
            user,
            "/v1/expenses",
            {
                "author": book["owner"],
                "relation": book["relation"],
                "operation": str(uuid4()),
                "label": label,
                "cents": 100,
                "ownPaid": 100,
                "peerPaid": 0,
                "beneficiary": "self",
                "uses": [{"label": "旅行", "cents": 100}],
            },
        )
    row = next(
        x for x in client.get("/v1/content", headers=bearer(a)).json()["items"] if x["outgoing"]
    )
    with Session(engine) as db:
        owner = db.scalar(select(Membership).where(Membership.member_ref == UUID(row["creator"])))
        gift = GiftCopy(
            owner=owner.person_id,
            title="我的成长礼",
            accepted_at=datetime.now(UTC),
            byline="甲",
            subjects=["甲", "乙"],
            exporters=["甲", "乙"],
            body="生日快乐",
        )
        db.add(gift)
        db.commit()
        request = {"section": "personal", "item": "", "stamp": ""}
        view = post(client, a, URL, request)
        assert sorted(e["kind"] for e in view["entries"]) == sorted(
            ["个人资料", "本人账目", "成长礼"]
        )
        for e in view["entries"]:
            body = post(client, a, URL, request | {"stamp": view["stamp"], "item": e["item"]})[
                "body"
            ]
            assert "家人车票" not in body
            if e["kind"] == "成长礼":
                assert "生日快乐" in body
            if e["kind"] == "本人账目":
                assert "自己的车票" in body
        gift.exporters = ["甲"]
        db.commit()
        post(client, a, URL, request | {"stamp": view["stamp"]}, 409)
        assert "成长礼" not in str(post(client, a, URL, request))
