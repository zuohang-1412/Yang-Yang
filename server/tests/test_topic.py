from sqlalchemy.orm import Session

from .support import bearer
from .test_admin import seed
from .test_experience_discussion import provision as base
from .test_interest_groups import provision as groups
from .test_parent_invitations import post

topics = [
    "恋爱婚姻",
    "备孕孕期",
    "育儿",
    "好物",
    "家庭生活",
    "美食营养",
    "运动健身",
    "成长教育",
    "父母养老",
    "人生故事",
]


def provision(number, users):
    room = base(number, users)
    room.groups = groups(number, users).groups
    posts = room.discussion["posts"]
    for i, title in enumerate(
        [
            "婚礼花束",
            "孕期日记",
            "积木游戏",
            "保温杯甲",
            "收纳盒",
            "同龄家庭食谱",
            "晨跑",
            "阅读角",
            "陪伴散步",
            "故乡",
            "保温杯乙",
        ]
    ):
        k = f"P{i}"
        product = i in (3, 10)
        room.items[k] = ["cm_tree", title, "评价" if product else "菜谱" if i == 5 else "话题"]
        posts[k] = {
            "topic": topics[3 if product else i],
            "source": "公开摘录",
            "picture": posts["菜谱"]["picture"],
            "clip": posts["灵感"]["clip"] if i == 5 else "",
        }
        if product:
            posts[k].update(model="A1" if i == 3 else "B2", spec="300ml" if i == 3 else "500ml")
    return room


def test_topic(client, engine, accepted, monkeypatch):
    monkeypatch.setenv("YY_MODERATION_DRILL", "1")
    users = seed(client, engine, 4890)[:4]

    def family(query):
        return post(client, users[1], "/v1/calendar/read", {"query": query})["items"][0]

    ref = family("")["selfRef"]
    event = {
        "key": "one",
        "book": "私密",
        "title": "家庭牙科",
        "place": "门诊",
        "start": 1800000000000,
        "end": 1800003600000,
        "day": False,
        "first": 60,
        "second": 10,
        "guests": [],
    }
    assert (
        client.post(
            "/v1/calendar/save",
            headers=bearer(users[1]),
            json={"owner": ref, "revision": 0, "books": "私密", "events": [event], "windows": []},
        ).status_code
        == 204
    )
    before = family("家庭牙科")["events"]
    assert before
    with Session(engine) as db:
        db.add(provision(389, users))
        db.commit()

    def send(n=1, action="检索", **kw):
        r = client.post(
            "/v1/me/discussion", headers=bearer(users[n]), json=dict(action=action, **kw)
        )
        assert r.status_code == 200
        return r.json()

    assert not send(0, query="一起读海岛")["posts"]
    assert not send(query="家庭牙科")["posts"]
    for topic in topics:
        assert send(topic=topic)["posts"]
    assert len(send(topic="美食营养", media="视频", query="同龄")["posts"]) == 1
    assert not send(topic="育儿", media="视频")["posts"]
    assert [p["spec"] for p in send(topic="好物", media="图文")["posts"]] == ["300ml", "500ml"]
    assert send(query="B2")["posts"][0]["model"] == "B2"
    q = send(1, "提问", item="P3", message="私密杯盖")["threads"][0]
    send(0, "回复", item="P3", thread=q["key"], message="私密螺纹")
    assert not send(query="私密")["posts"]
    assert not send(3, "详情", item="P3")["threads"]
    for n in (1, 3):
        assert send(n, "搜索", query="保温杯")["history"] == [{"term": "保温杯"}]
    assert not send(1, "清除记录")["history"]
    assert not send(1, "搜索", query="旧请求")["history"]
    assert not send()["history"]
    assert send(3)["history"] == [{"term": "保温杯"}]
    fresh = send(1, "搜索", query="新词", generation=1)
    assert fresh["history"] == [{"term": "新词"}]
    assert send(1, "清除记录", generation=0)["history"] == fresh["history"]

    assert family("家庭牙科")["events"] == before
    for v, (actor, action, item, reason) in enumerate(
        [
            (2, "下架", "P3", "违反社区规则"),
            (0, "撤回", "P10", "本人申请"),
            (1, "屏蔽", "P5", "个人偏好"),
        ]
    ):
        assert client.post(
            "/v1/me/moderation",
            headers=bearer(users[actor]),
            json={"item": item, "action": action, "version": v, "reason": reason},
        ).is_success
        assert item not in [p["key"] for p in send()["posts"]]
        assert item not in [p["key"] for p in send(action="推荐")["posts"]]
