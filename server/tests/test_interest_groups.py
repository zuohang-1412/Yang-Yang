from concurrent.futures import ThreadPoolExecutor
from uuid import uuid4

from sqlalchemy.orm import Session

from .moderation_fixture import room_for
from .support import bearer, credentials


def provision(number, users):
    room = room_for(number, users)
    room.groups = {
        name: {
            "members": {k: uuid4().hex for k in ("cm_tree", "cm_cloud", "cm_sun")},
            "manager": "cm_tree",
            "invites": {},
            "revision": 0,
            "topics": {
                "周末计划": {
                    "author": "cm_sun",
                    "text": text,
                    "status": "待审",
                    "pin": False,
                    "cases": {},
                    "blocks": [],
                }
            },
        }
        for name, text in [("阅读组", "一起读海岛"), ("园艺组", "一起种薄荷")]
    }
    return room


def test_groups(client, engine, accepted, monkeypatch):
    users = [
        client.post("/v1/registrations", json=credentials(i) | {"nickname": "小苗"}).json()
        for i in range(4750, 4754)
    ]
    with Session(engine) as db:
        db.add(provision(375, users))
        db.commit()

    def send(n, req=None):
        return client.post(
            "/v1/me/groups", headers=bearer(users[n]), json=req or {"action": "查看"}
        )

    assert send(1).status_code == 404
    monkeypatch.setenv("YY_MODERATION_DRILL", "1")
    accepted["appeals"] = False
    assert send(1).status_code == 404
    accepted["appeals"] = True
    a, b = "阅读组", "园艺组"

    def option(n, label, g=a):
        return next(
            x["request"]
            for x in send(n).json()["options"]
            if x["label"] == label and x["request"]["group"] == g
        )

    def act(n, label, g=a):
        assert send(n, option(n, label, g)).is_success

    assert a not in send(1).text
    for g in (a, b):
        act(0, "邀请 cm_sky", g)
        act(2, "审核通过", g)
        act(0, "置顶", g)
    old = option(1, "接受")
    assert send(3, old).status_code == 403
    assert "海岛" not in send(1).text
    for op in ("检索", "详情", "收藏", "查看", "案件"):
        path = "moderation" if op in ("查看", "案件") else "discussion"
        response = client.post(
            "/v1/me/" + path,
            headers=bearer(users[1]),
            json={"action": op, "item": "周末计划"}
            | ({"version": 0} if path == "moderation" else {}),
        )
        assert response.status_code in (200, 403, 404, 409)
        assert "海岛" not in response.text and "薄荷" not in response.text
    assert all(u["profile"]["yangyangId"] not in send(0).text for u in users)
    act(1, "拒绝", b)
    with ThreadPoolExecutor(2) as pool:
        assert sorted(pool.map(lambda _: send(1, old).status_code, range(2))) == [200, 409]
    leave = option(1, "退出小组")
    assert send(1, leave | {"action": "取消置顶", "topic": "周末计划"}).status_code == 403
    act(1, "退出小组")
    assert "海岛" not in send(1).text
    act(0, "邀请 cm_sky")
    assert send(1, old).status_code == 409
    act(1, "接受")
    assert send(1, leave).status_code == 409
    assert "薄荷" not in send(1).text
    act(1, "举报")
    act(1, "投诉")
    assert "cm_sky" not in send(2).text
    act(1, "屏蔽")
    assert "海岛" not in send(1).text
    act(2, "下架")
    assert [
        x["request"]["group"] for x in send(0).json()["options"] if x["label"] == "取消置顶"
    ] == [b]
    act(2, "删除")
    act(3, "撤回", b)
    assert "海岛" not in send(2).text and "薄荷" not in send(0).text
    with Session(engine) as db:
        from yangyang.identity.models import ModerationRoom

        data = db.get(ModerationRoom, 375).groups
        cases = data[a]["topics"]["周末计划"]["history"]
        assert {c["kind"] for c in cases} == {"举报", "投诉"}
        assert all(c["result"] == "下架" for c in cases)
        assert not data[b]["topics"]["周末计划"].get("history")
    act(0, "退出小组")
    assert a not in send(2).text
    act(2, "退出小组", b)
    assert b not in send(0).text


def test_safety(client, engine, accepted, monkeypatch):
    monkeypatch.setenv("YY_MODERATION_DRILL", "1")
    users = [
        client.post("/v1/registrations", json=credentials(i) | {"nickname": "小禾"}).json()
        for i in range(4730, 4734)
    ]
    with Session(engine) as db:
        db.add(provision(373, users))
        db.commit()

    def read(n, body=None):
        return client.post(
            "/v1/me/groups", headers=bearer(users[n]), json=body or {"action": "查看"}
        ).json()

    def act(n, label):
        return read(n, next(x["request"] for x in read(n)["options"] if x["label"] == label))

    act(2, "审核通过")
    act(0, "置顶")

    def govern(n, item, action, reason, v):
        assert client.post(
            "/v1/me/moderation",
            headers=bearer(users[n]),
            json={"action": action, "item": item, "reason": reason, "version": v},
        ).is_success

    govern(1, "R103", "举报", "未成年人风险", 0)
    assert "海岛" not in read(0)["summary"]
    govern(2, "R101", "封禁", "违反社区规则", 1)
    assert not read(0)["options"] and not read(2)["options"]
    from yangyang.identity.groups import restrict
    from yangyang.identity.models import ModerationRoom

    with Session(engine) as db:
        room = db.get(ModerationRoom, 373)
        for group in room.groups.values():
            assert group["closed"] == "封禁"
            topic = group["topics"]["周末计划"]
            assert topic["text"] and not topic["pin"] and topic["status"] == "保护停显"
        restrict(room, "cm_sun", "注销")
        assert all(
            not g["topics"]["周末计划"]["text"] and g["closed"] == "封禁"
            for g in room.groups.values()
        )
    govern(2, "R101", "解封", "复核无违规", 2)
    assert not read(0)["options"]


def test_family_boundary(client, engine, accepted, monkeypatch):
    from .test_child_registration import CREATE, form, pair
    from .test_families import families
    from .test_invitations import register

    monkeypatch.setenv("YY_MODERATION_DRILL", "1")
    a, b, home = pair(client, 4740)
    assert client.post(CREATE, json=form(client, engine, a, home), headers=bearer(a)).is_success
    before = families(client, a)
    users = [a, b, register(client, 4742), register(client, 4743)]
    with Session(engine) as db:
        db.add(provision(374, users))
        db.commit()

    def read(n, body=None):
        r = client.post("/v1/me/groups", headers=bearer(users[n]), json=body or {"action": "查看"})
        assert r.is_success
        for private in (
            "豆豆",
            home["familyId"],
            before[0]["children"][0]["childRef"],
            "partner",
            "children",
        ):
            assert private not in r.text
        return r.json()

    def act(n, label):
        return read(n, next(x["request"] for x in read(n)["options"] if x["label"] == label))

    assert not read(1)["options"]
    act(0, "邀请 cm_sky")
    act(1, "接受")
    act(2, "审核通过")
    act(0, "置顶")
    act(1, "未成年人风险")
    assert "海岛" not in read(0)["summary"]
    act(2, "下架")
    assert "海岛" not in read(3)["summary"]
    act(1, "退出小组")
    assert before == families(client, a)
    assert families(client, users[3]) == []
