import base64
import io

from PIL import Image, ImageDraw
from sqlalchemy.orm import Session

from .moderation_fixture import room_for
from .support import bearer, credentials, sample_video


def dish():
    image = Image.new("RGB", (320, 200), "#486663")
    draw = ImageDraw.Draw(image)
    draw.ellipse((42, 8, 278, 192), "ivory")
    draw.ellipse((60, 23, 260, 177), "#ffcb56")
    for x, y in [(112, 68), (148, 112), (190, 72)]:
        draw.ellipse((x - 22, y - 18, x + 22, y + 18), "tomato")
        draw.line((x, y - 10, x + 8, y - 24), "green", 6)
    out = io.BytesIO()
    image.save(out, "PNG")
    return base64.b64encode(out.getvalue()).decode()


def provision(number, users):
    room = room_for(number, users)
    room.items = {
        k: ["cm_tree", v, k]
        for k, v in {
            "书中讨论": "其他读者想法 · 小舟说，第三章的灯塔像一个约定。",
            "菜单": "周末菜单 · 番茄烘蛋配全麦面包",
            "设计": "配色设计 · 金黄搭配青绿",
            "灵感": "灵感笔记 · 观察短片里的色彩",
            "菜谱": "番茄烘蛋 · 小火加盖至蛋液凝固",
        }.items()
    }
    room.discussion = {
        "posts": {
            k: {
                "topic": "阅读" if k == "书中讨论" else "餐桌",
                "source": "晚风 / " + ("《海岛》第三章" if k == "书中讨论" else k + "手记"),
                "picture": dish() if k != "书中讨论" else "",
                "clip": base64.b64encode(sample_video()[:-262144]).decode() if k == "灵感" else "",
            }
            for k in room.items
        }
    }
    return room


def test_private(client, engine, accepted, monkeypatch):
    users = [
        client.post("/v1/registrations", json=credentials(i) | {"nickname": "苗苗"}).json()
        for i in range(4710, 4714)
    ]
    with Session(engine) as db:
        db.add(provision(371, users))
        db.commit()

    def send(n, action="详情", item="书中讨论", **kw):
        return client.post(
            "/v1/me/discussion", headers=bearer(users[n]), json=dict(item=item, action=action, **kw)
        )

    assert send(1).status_code == 404
    monkeypatch.setenv("YY_MODERATION_DRILL", "1")
    assert "第三章" in send(1, "检索", query="阅读").text
    for k in ("菜单", "设计", "灵感", "菜谱", "书中讨论"):
        for a in ("收藏", "取消", "收藏"):
            for _ in range(2):
                assert send(1, a, k).json()["saved"] == (a == "收藏")
    assert send(1, "详情", "灵感").json()["clip"]
    for n in [1, 3]:
        assert send(n, "提问", message=f"问题{n}").is_success
    threads = send(0).json()["threads"]
    assert len(threads) == 2
    key = threads[0]["key"]
    assert send(0, "回复", thread=key, message="仅给第一人").is_success
    assert "仅给第一人" in send(1).text
    for n in [2, 3]:
        assert send(n, "回复", thread=key, message="冒充").status_code == 403
        for a in ("详情", "检索", "我的收藏", "收藏"):
            r = send(n, a)
            assert "问题1" not in r.text and "仅给第一人" not in r.text
    assert send(1, "追评", message="做过", picture=dish()).status_code == 422
    assert send(1, "追评", "菜谱", message="做过", picture=dish()).json()["drafts"][0]["picture"]
    assert not send(0, "详情", "菜谱").json()["drafts"]
    for v, (n, a, k, reason) in enumerate(
        [
            (0, "撤回", "书中讨论", "本人申请"),
            (2, "下架", "灵感", "违反社区规则"),
            (3, "举报", "菜单", "未成年人风险"),
            (1, "屏蔽", "设计", "个人偏好"),
            (1, "取消屏蔽", "设计", "个人偏好"),
            (2, "封禁", "菜谱", "违反社区规则"),
        ]
    ):
        assert client.post(
            "/v1/me/moderation",
            headers=bearer(users[n]),
            json={"item": k, "version": v, "action": a, "reason": reason},
        ).is_success
        if a == "取消屏蔽":
            continue
        for op in ("详情", "收藏", "提问", "追评", "回复"):
            assert send(1, op, k, message="迟到", thread=key).status_code == 403
        assert k not in send(1, "我的收藏").text
    assert send(1, "我的收藏").json()["invalid"] == 5
    assert client.post(
        "/v1/me/moderation",
        headers=bearer(users[2]),
        json={"item": "菜谱", "version": 6, "action": "解封", "reason": "复核无违规"},
    ).is_success
    assert send(1, "详情", "菜谱").json()["picture"]
    root = "/v1/me/closure/"
    auth = bearer(users[0])
    ticket = client.post(
        root + "preview", headers=auth, json={"password": credentials(4710)["password"]}
    ).json()["ticket"]
    assert client.post(
        root + "decision", headers=auth, json={"ticket": ticket, "confirmed": True}
    ).is_success
    assert send(1, "我的收藏").json()["invalid"] == 5
    assert not send(1, "检索").json()["posts"]
    for op in ("详情", "提问", "追评", "回复", "收藏"):
        assert send(1, op, "菜谱", message="迟到").status_code == 403


def test_erasure_and_block(client, engine, accepted, monkeypatch):
    from yangyang.identity.models import ModerationRoom

    users = [
        client.post("/v1/registrations", json=credentials(i) | {"nickname": "小米"}).json()
        for i in range(4720, 4724)
    ]
    monkeypatch.setenv("YY_MODERATION_DRILL", "1")
    with Session(engine) as db:
        room = provision(372, users)
        room.items["菜单"][0] = "cm_sky"
        db.add(room)
        db.commit()

    def stored():
        with Session(engine) as db:
            return db.get(ModerationRoom, 372).discussion

    def act(n, action, item="灵感", **kw):
        return client.post(
            "/v1/me/discussion",
            headers=bearer(users[n]),
            json={"action": action, "item": item, "message": "演练", **kw},
        )

    def govern(n, a, k, v, reason):
        assert client.post(
            "/v1/me/moderation",
            headers=bearer(users[n]),
            json={"item": k, "version": v, "action": a, "reason": reason},
        ).is_success

    for n in (1, 3):
        for k in ("灵感", "设计"):
            for a in ("收藏", "提问", "追评"):
                assert act(n, a, k).is_success
    key = act(1, "详情").json()["threads"][0]["key"]
    govern(0, "屏蔽", "菜单", 0, "个人偏好")
    assert not act(1, "详情").json()["threads"]
    assert len(act(0, "详情").json()["threads"]) == 1
    assert act(0, "回复", thread=key).status_code == 403
    assert act(1, "提问").status_code == 403
    govern(0, "取消屏蔽", "菜单", 1, "个人偏好")
    govern(2, "封禁", "菜单", 2, "违反社区规则")
    for a in ("提问", "追评", "收藏", "取消"):
        assert act(1, a).status_code == 403
    govern(2, "解封", "菜单", 3, "复核无违规")
    govern(0, "撤回", "灵感", 4, "本人申请")
    govern(0, "删除", "灵感", 5, "本人申请")
    data = stored()
    assert "灵感" not in data["posts"] and "灵感" not in data["threads"]
    assert "设计" in data["posts"] and len(data["threads"]["设计"]) == 2
    root = "/v1/me/closure/"
    auth = bearer(users[1])
    ticket = client.post(
        root + "preview", headers=auth, json={"password": credentials(4721)["password"]}
    ).json()["ticket"]
    assert client.post(
        root + "decision", headers=auth, json={"ticket": ticket, "confirmed": True}
    ).is_success
    data = stored()
    assert "菜单" not in data["posts"]
    assert "cm_sky" not in data["saved"] and "cm_sky" not in data["drafts"]
    assert [t["reader"] for t in data["threads"]["设计"]] == ["cm_sun"]
    assert data["saved"]["cm_sun"] == ["灵感", "设计"]
    assert data["drafts"]["cm_sun"]["设计"]
