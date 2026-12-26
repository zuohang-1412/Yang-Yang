from uuid import uuid4

from sqlalchemy import text

from .support import bearer
from .test_invitations import register


def test_health(client, engine):
    a, b, c = [register(client, i) for i in range(8940, 8943)]

    def call(user, action, status=200, **kw):
        body = {"owner": a["profile"]["yangyangId"], "category": "血压", "action": action}
        if action == "代记":
            body["requestId"] = str(uuid4())
        r = client.post("/v1/health", headers=bearer(user), json=body | kw)
        assert r.status_code == status, r.text
        return r.json()

    for cat in ["血压", "血糖", "心率", "过敏", "视力", "体检", "慢病"]:
        call(a, "代记", category=cat, value="001.20", unit="原单位")
        assert call(a, "查看", category=cat)["items"][0]["value"] == "001.20"
    for action in ["查看", "代记", "导出", "分享"]:
        grant = {"recipient": b["profile"]["yangyangId"], "right": action}
        args = {"value": "120/80", "unit": "mmHg"} if action == "代记" else {}
        call(b, action, 403, **args)
        for minutes in [30, 10]:
            assert call(a, "授权", minutes=minutes, **grant)["grants"][0]["right"] == action
            res = call(b, action, **args)
            assert not res["grants"]
            if action == "代记":
                assert not res["items"]
                note = call(a, "查看")["items"][0]
                assert note["author"] == b["profile"]["yangyangId"]
                assert note["unit"] == "mmHg"
            elif action in {"导出", "分享"}:
                assert res["items"] and all(not i["id"] and not i["author"] for i in res["items"])
            call(b, "授权", 403, minutes=15, **grant)
            call(b, "权限", 403)
            call(c, action, 403, **args)
            call(b, action, 403, category="血糖", **args)
            for other in {"查看", "代记", "导出", "分享"} - {action}:
                call(b, other, 403)
        call(a, "授权", minutes=0, **grant)
        call(b, action, 403, **args)
        call(a, "授权", minutes=1, **grant)
        with engine.begin() as db:
            db.execute(text("update health_grants set until_at=now()"))
        call(b, action, 403, **args)

    grant = {"recipient": b["profile"]["yangyangId"], "right": "代记"}
    call(a, "授权", minutes=10, **grant)
    entry = {"requestId": str(uuid4()), "value": "123/77", "unit": "mmHg"}
    count = len(call(a, "查看")["items"])
    for _ in range(2):
        assert not call(b, "代记", **entry)["items"]
    call(b, "代记", 409, **(entry | {"value": "122/77"}))
    assert len(call(a, "查看")["items"]) == count + 1
    call(a, "授权", minutes=0, **grant)
    call(b, "代记", 403, **entry)
