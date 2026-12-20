from uuid import UUID

from sqlalchemy import select
from sqlalchemy.orm import Session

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
