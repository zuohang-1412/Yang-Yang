from concurrent.futures import ThreadPoolExecutor

from sqlalchemy import text
from sqlalchemy.orm import Session

from yangyang.identity.moderation import reasons

from .moderation_fixture import room_for
from .support import bearer, credentials


def test_moderation(client, engine, accepted, monkeypatch):
    users = [
        client.post("/v1/registrations", json=credentials(i) | {"nickname": "小禾"}).json()
        for i in range(3691, 3695)
    ]
    author, reader, staff, other = users
    path = "/v1/me/moderation"

    def act(user, action="查看", item="R101", version=0, reason=None):
        return client.post(
            path,
            headers=bearer(user),
            json={
                "reason": reason or ("违反社区规则" if action == "下架" else min(reasons(action))),
                "action": action,
                "item": item,
                "version": version,
            },
        )

    assert act(reader).status_code == 404
    monkeypatch.setenv("YY_MODERATION_DRILL", "1")
    with Session(engine) as session:
        session.add(room_for(1, users))
        session.commit()
    monkeypatch.delenv("YY_MODERATION_DRILL")
    assert act(reader).status_code == 404
    monkeypatch.setenv("YY_MODERATION_DRILL", "1")
    outsider = client.post(
        "/v1/registrations", json=credentials(3896) | {"nickname": "清风"}
    ).json()
    assert act(outsider).status_code == 403
    assert act(reader, item="missing").status_code == 404
    accepted["staffing"] = False
    assert act(reader, "副本").status_code == 404
    accepted["staffing"] = True
    assert act(reader, "副本").json()["content"]
    assert act(reader, "举报", reason="本人申请").status_code == 422
    assert act(reader, "下架").status_code == 403
    assert act(staff, "撤回").status_code == 403
    assert act(reader, "举报").is_success
    assert act(reader, "举报").is_success
    assert act(reader, "举报", reason="未成年人风险").status_code == 409
    assert "M1-R101" in act(reader, "案件").text
    assert "cm_sky" not in act(author, "案件").text
    assert act(other, "案件").status_code == 403
    assert reader["profile"]["yangyangId"] not in act(author).text
    assert act(reader, "投诉", version=1).is_success
    assert act(reader, "屏蔽", version=2).is_success
    assert not act(reader).json()["content"]
    assert act(other).json()["content"]
    assert act(staff, "下架", version=3).is_success
    assert act(other, "副本").status_code == 403
    assert act(author, "申诉", version=4).is_success
    assert act(other).json()["status"] == "不可访问"
    assert act(other).json()["history"] == ""
    assert act(author, "撤回", version=5).is_success
    assert act(staff, "通过", version=5).status_code == 409
    assert act(staff, "通过", version=6).status_code == 403
    assert not act(other).json()["content"]
    assert act(staff, "删除", version=6).status_code == 403
    assert act(other, "删除", version=6).status_code == 403
    assert act(author, "删除", version=6).is_success
    with engine.begin() as c:
        assert c.scalar(text("select items->'R101'->>1 from moderation_rooms where id=1")) == ""
    assert act(other, item="R104").json()["content"]
    assert act(author, "删除", "T102", 7).status_code == 403
    assert act(other, item="T102").json()["content"]
    assert act(staff, "封禁", "T102", 7).is_success
    assert not act(other, item="T102").json()["content"]
    assert act(other, item="R103").json()["content"]
    assert act(author, "举报", "R103", 8).status_code == 403
    assert act(author, "撤回", "T102", 8).is_success
    assert not act(other, item="R104").json()["content"]
    assert act(author, "删除", "T102", 9).is_success
    assert act(other, "副本", "T102").status_code == 403
    assert act(other, "删除", "R103", 10).status_code == 403

    with ThreadPoolExecutor(2) as pool:
        results = list(pool.map(lambda _: act(reader, "举报", "R103", 10), range(2)))
    assert all(r.json()["version"] == 11 for r in results)
    assert act(staff, "下架", "R103", 11).is_success
    assert act(other, "申诉", "R103", 12).is_success
    with ThreadPoolExecutor(2) as pool:
        withdraw = pool.submit(act, other, "撤回", "R103", 13)
        approve = pool.submit(act, staff, "通过", "R103", 13)
    assert sorted([withdraw.result().status_code, approve.result().status_code]) == [200, 409]
    if withdraw.result().status_code == 409:
        assert act(other, "撤回", "R103", 14).is_success
    assert act(reader, "副本", "R103").status_code == 403
    root = "/v1/me/closure/"
    ticket = client.post(
        root + "preview", headers=bearer(other), json={"password": credentials(3694)["password"]}
    ).json()["ticket"]
    assert client.post(
        root + "decision", headers=bearer(other), json={"ticket": ticket, "confirmed": True}
    ).is_success
    assert act(other).status_code == 401
    assert act(reader, item="R103").json()["status"] == "已注销"
    with engine.begin() as c:
        roster, events = c.execute(
            text("select roster,events from moderation_rooms where id=1")
        ).one()
        assert roster["cm_sun"] is None and events[-1]["action"] == "注销"
        assert events[0]["actor"] == "cm_sky" and events[0]["time"]

    v = act(reader).json()["version"]
    assert act(staff, "解封", "R104", v).is_success
    assert act(reader, "取消屏蔽", "R104", v + 1).is_success
    assert act(reader, "举报", "R104", v + 2, "未成年人风险").is_success
    assert act(author, "副本", "R104").status_code == 403
    assert "保护停显" in act(staff, item="R104").text
    assert "M1-R104" in act(reader, item="R104").text
    v = act(staff).json()["version"]
    assert act(staff, "下架", "R104", v, "未成年人风险").is_success
    assert act(author, "申诉", "R104", v + 1).is_success
    assert act(staff, "通过", "R104", v + 2).status_code == 403
    assert act(staff, "驳回", "R104", v + 2).is_success


def test_protection_by_reviewer(client, engine, accepted, monkeypatch):
    users = [
        client.post("/v1/registrations", json=credentials(i) | {"nickname": "小禾"}).json()
        for i in range(3891, 3895)
    ]
    with Session(engine) as session:
        session.add(room_for(2, users))
        session.commit()
    monkeypatch.setenv("YY_MODERATION_DRILL", "1")
    path = "/v1/me/moderation"

    def send(user, action, version, reason):
        return client.post(
            path,
            headers=bearer(user),
            json={"item": "R101", "action": action, "version": version, "reason": reason},
        )

    author, reader, staff, other = users
    assert (
        client.post(path, json={"item": "R101", "action": "查看", "version": 0}).status_code == 401
    )
    assert send(staff, "下架", 0, "未成年人风险").is_success
    assert send(author, "申诉", 1, "本人申请").is_success
    assert send(staff, "通过", 2, "复核无违规").status_code == 403
    assert send(reader, "副本", 2, "").status_code == 403
    assert send(other, "查看", 2, "").json()["status"] == "不可访问"
