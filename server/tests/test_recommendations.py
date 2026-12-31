from sqlalchemy.orm import Session

from yangyang.identity.models import ModerationRoom

from .support import bearer
from .test_admin import seed
from .test_parent_invitations import post
from .test_topic import provision


def test_recommendations(client, engine, accepted, monkeypatch):
    monkeypatch.setenv("YY_MODERATION_DRILL", "1")
    users = seed(client, engine, 4910)[:4]
    with Session(engine) as db:
        db.add(provision(390, users))
        db.commit()

    def send(action, n=1, status=200, **kw):
        r = client.post(
            "/v1/me/discussion", headers=bearer(users[n]), json=dict(action=action, **kw)
        )
        assert r.status_code == status
        return r.json()

    def stored():
        with Session(engine) as db:
            return db.get(ModerationRoom, 390).discussion["preferences"]["cm_sky"]

    def keys(v):
        return [p["key"] for p in v["posts"]]

    base = keys(send("推荐"))
    accepted["minors"] = False
    for action in ("推荐", "检索", "详情", "点赞"):
        send(action, item="P3", status=404)
    accepted["minors"] = True
    send("点赞", item="P3")
    send("关注", item="P3")
    send("评论", item="P3", message="杯口很光滑")
    send("提问", item="P3", message="仅双方")
    other = send("详情", 3, item="P3")
    assert "杯口很光滑" in str(other) and "仅双方" not in str(other)
    assert not other["following"] and other["likes"] == 1
    assert keys(send("推荐")) == base
    assert keys(send("开启个性化"))[0] == "P3"
    assert keys(send("减少同类", item="P3", revision=1))[-2:] == ["P3", "P10"]
    assert keys(send("关闭个性化", revision=2)) == base
    send("拒绝统计", revision=3)
    off = send("推荐", revision=4)
    assert not off["statistics"] and off["opens"] == 0
    assert "opens" not in stored() and not stored()["statistics"]
    send("同意统计", revision=4)
    assert send("推荐", revision=5)["opens"] == 1
    assert stored()["opens"] == 1
    send("核对")
    assert send("检索")["opens"] == 1
    send("撤回统计", revision=5)
    send("同意统计", revision=4, status=409)
    off = send("推荐", revision=6)
    assert not off["statistics"] and off["opens"] == 0
    assert "opens" not in stored() and not stored()["statistics"]
    assert send("推荐", 3)["revision"] == 0
    send("屏蔽作者", item="P3")
    assert "P3" not in keys(send("推荐")) and "P10" not in keys(send("检索"))
    send("详情", item="P3", status=403)


def test_follow_is_not_family_or_group_membership(client, engine, accepted, monkeypatch):
    from .test_child_registration import CREATE, form, pair
    from .test_families import families
    from .test_invitations import register

    monkeypatch.setenv("YY_MODERATION_DRILL", "1")
    a, b, home = pair(client, 4920)
    assert client.post(CREATE, json=form(client, engine, a, home), headers=bearer(a)).is_success
    before = families(client, a)
    reader = register(client, 4923)
    with Session(engine) as db:
        db.add(provision(391, [a, b, register(client, 4922), reader]))
        db.commit()

    def groups():
        return post(client, reader, "/v1/me/groups", {"action": "查看"})

    initial = groups()
    for action in ("关注", "详情", "开启个性化", "推荐", "取消关注"):
        value = post(client, reader, "/v1/me/discussion", {"action": action, "item": "P3"})
        for private in (
            "豆豆",
            home["familyId"],
            before[0]["children"][0]["childRef"],
            "一起读海岛",
        ):
            assert private not in str(value)
        assert not families(client, reader)
        assert groups() == initial
        assert families(client, a) == before
