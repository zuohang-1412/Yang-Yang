import json
from concurrent.futures import ThreadPoolExecutor
from uuid import uuid4

from sqlalchemy import text

from .support import bearer, credentials
from .test_child_roles import actor_id, manage, verify
from .test_invitations import register
from .test_parent_invitations import post
from .test_solo import SOLO, permit

URL = "/v1/bindings"


def test_binding(client, engine, monkeypatch):
    from .test_families import families

    parent, other = [register(client, i) for i in (7311, 7312)]
    post(client, parent, SOLO, permit(engine, parent) | {"nickname": "豆豆"})
    with engine.begin() as c:
        a = actor_id(c, parent)
        kid = c.scalar(text("select child_id from child_managers where account_id=:a"), {"a": a})
        verify(c, kid, a)
        verify(c, kid, actor_id(c, other))
        manage(c, kid, actor_id(c, other), "joint")
        c.execute(
            text(
                "update child_origins set birth_date=current_date-interval '7 years' where child_id=:k"
            ),
            {"k": kid},
        )
    family = [other] + [register(client, i) for i in range(7313, 7317)]
    counts = text(
        "select count(*),count(account_id) from memberships join people using(person_id) where family_id=:f"
    )
    with engine.begin() as c:
        f = c.scalar(text("select family_id from memberships where person_id=:k"), {"k": kid})
        for user in family:
            c.execute(
                text(
                    "insert into memberships(family_id,person_id,manages_roster) select :f,person_id,false from people where account_id=:a"
                ),
                {"f": f, "a": actor_id(c, user)},
            )
        assert tuple(c.execute(counts, {"f": f}).one()) == (7, 6)
    assert families(client, parent)[0]["boundChildren"] == 0
    ref = client.get("/v1/home-joins", headers=bearer(parent)).json()["choices"][0]["authorization"]
    start = post(client, parent, URL, {"authorization": ref})
    body = {
        "ref": start["ref"],
        "code": start["code"],
        "password": "fictional-123",
        "phone": credentials(7399)["phone"],
        "existing": False,
        "consent": True,
    }
    for outcome in ("expired", "denied"):
        trial = post(client, parent, URL, {"authorization": ref})
        data = body | {"ref": trial["ref"], "code": trial["code"]}
        if outcome == "expired":
            with engine.begin() as c:
                c.execute(
                    text("update child_bindings set expires=now() where ref=:r"),
                    {"r": trial["ref"]},
                )
            assert client.post(URL + "/accept", json=data).status_code == 409
        else:
            got = client.post(URL + "/accept", json=data).json()
            deny = {"ref": trial["ref"], "target": got["target"], "approve": False}
            assert post(client, other, URL + "/review", deny)["status"] == "denied"
            post(client, parent, URL + "/review", deny | {"approve": True}, 409)
    lookup = {"code": start["code"], "nickname": "小满"}
    assert client.post(URL + "/preview", json=lookup).status_code == 409
    assert (
        client.post(URL + "/preview", json=lookup | {"nickname": "豆豆"}).json()["ref"]
        == start["ref"]
    )
    for change in ({"ref": trial["ref"]},):
        assert client.post(URL + "/accept", json=body | change).status_code == 409
    for change in ({"password": "short"}, {"sms": "123456"}, {"phone": "123"}, {"phone": ""}):
        assert client.post(URL + "/accept", json=body | change).status_code == 422
    target = client.post(URL + "/accept", json=body)
    assert target.status_code == 200, target.text
    assert client.post(URL + "/accept", json=body).status_code == 409
    vote = {"ref": start["ref"], "target": target.json()["target"], "approve": True}
    assert client.get(URL, headers=bearer(family[-1])).json()["items"] == []
    post(client, family[-1], URL + "/review", vote, 409)
    post(client, parent, URL + "/review", vote | {"target": "YY0000000000"}, 409)
    assert post(client, parent, URL + "/review", vote)["status"] == "waiting"

    def growth():
        return client.get("/v1/growth", headers=bearer(parent)).json()["items"][0]

    post(
        client,
        parent,
        "/v1/growth/tooth",
        {
            "ticket": growth()["ticket"],
            "requestId": str(uuid4()),
            "revision": 0,
            "position": "LL4",
            "source": "",
            "day": "2025-01-01",
        },
    )
    teeth = [{"position": "LL4", "day": "2025-01-01"}]
    login = credentials(7399) | {"password": body["password"]}
    assert client.post("/v1/sessions", json=login).status_code == 401
    with engine.begin() as c:
        c.execute(
            text(
                "insert into growth_entries(entry_id,member_ref,author,activity) select gen_random_uuid(),member_ref,:a,'read' from memberships where person_id=:k"
            ),
            {"a": a, "k": kid},
        )
        entries = text(
            "select g.* from growth_entries g join memberships using(member_ref) where person_id=:k"
        )
        original = c.execute(entries, {"k": kid}).one()
        before = c.execute(text("select * from child_managers where child_id=:k"), {"k": kid}).all()
    assert post(client, other, URL + "/review", vote)["status"] == "bound"
    assert (
        client.post(
            URL + "/login",
            json={"publicId": vote["target"], "password": body["password"], "device": "ios"},
        ).status_code
        == 404
    )
    with engine.begin() as c:
        assert families(client, parent)[0]["boundChildren"] == 1
        assert tuple(c.execute(counts, {"f": f}).one()) == (7, 7)
        assert (
            c.scalar(
                text("select count(*) from child_managers where child_id=:k and account_id=:a"),
                {"k": kid, "a": a},
            )
            == 1
        )
    post(client, parent, URL + "/review", vote, 409)
    assert growth()["teeth"] == teeth
    child = client.post("/v1/sessions", json=login).json()
    assert child["profile"]["yangyangId"] == vote["target"]
    # Replaying a lost response must not create a second first entry.
    root = "/v1/me/records"
    key = {"kind": "diary", "record": str(uuid4())}
    payload = json.dumps(
        {
            "author": vote["target"],
            "body": "我的第一条",
            "time": "2026-12-23T09:00:00",
            "subject": "自己",
            "date": False,
        }
    )
    change = {"importing": False, "items": [key | {"version": 0, "payload": payload}]}

    def save(user):
        return client.put(root, headers=bearer(user), json=change)

    guardians = [bearer(parent), bearer(other)]
    window = {"startMs": 1797984000000, "endMs": 1798070400000}

    def surfaces(headers):
        index = client.get(root, headers=headers)
        overview = client.post(root + "/overview", headers=headers, json=window)
        assert index.status_code == overview.status_code == 200
        return index.json(), overview.json()

    before_private = [surfaces(h) for h in guardians]
    assert save(parent).status_code == save(other).status_code == 422
    with ThreadPoolExecutor(2) as pool:
        for response in pool.map(save, [child, child]):
            assert response.status_code == 200
            assert response.json()["items"][0]["version"] == 1
    assert len(surfaces(bearer(child))[1]["recent"]) == 1
    assert [surfaces(h) for h in guardians] == before_private
    for h in guardians:
        known = client.post(root + "/read", headers=h, json=key)
        absent = client.post(root + "/read", headers=h, json=key | {"record": str(uuid4())})
        assert known.status_code == absent.status_code == 404
        assert known.json() == absent.json()
    assert client.post(root + "/read", headers=bearer(child), json=key).json()["payload"] == payload
    # 独立读书笔记，不能把前一篇私人日记带进接收列表。
    works = "/v1/child-works"

    def board(user):
        response = client.get(works, headers=bearer(user))
        assert response.status_code == 200
        return response.json()

    note = str(uuid4())
    data = json.loads(payload) | {
        "title": "读书笔记",
        "body": "小熊去旅行",
        "readingNote": True,
        "restrictedText": "虚构受限片段",
        "audio": "虚构录音",
        "otherNotes": ["另一篇感想"],
    }
    item = key | {"record": note, "version": 0, "payload": json.dumps(data)}
    assert (
        client.put(
            root, headers=bearer(child), json={"importing": False, "items": [item]}
        ).status_code
        == 200
    )
    assert client.get(works, headers=bearer(child)).status_code == 409
    device = client.get("/v1/devices", headers=bearer(child)).json()["here"]
    post(
        client,
        child,
        "/v1/devices",
        {"password": login["password"], "code": device["code"], "recover": True},
    )
    scope = board(child)["assistance"]
    from .test_focus import exercise_focus

    exercise_focus(client, child, other, parent, board, engine, kid, login)
    assert len(scope) == 2 and all(row["schoolAge"] for row in scope)
    assert {row["role"] for row in scope} == {"primary", "joint"}
    assert board(parent)["assistance"] == []
    # 另一个家庭只有孩子时，不能把家长和家庭名交叉配对。
    home = uuid4()
    with engine.begin() as c:
        c.execute(text("insert into families(family_id,name) values (:h,'第二个家')"), {"h": home})
        c.execute(
            text(
                "insert into memberships(family_id,person_id,manages_roster) values (:h,:k,false)"
            ),
            {"h": home, "k": kid},
        )
    assert board(child)["assistance"] == scope
    with engine.begin() as c:
        c.execute(
            text(
                "insert into memberships(family_id,person_id,manages_roster) select :h,person_id,false from people where account_id=:a"
            ),
            {"h": home, "a": a},
        )
    extra = [row for row in board(child)["assistance"] if row["home"] == "第二个家"]
    assert len(extra) == 1 and extra[0]["publicId"] == parent["profile"]["yangyangId"]
    path = "/v1/allowance"
    choices = client.get(path, headers=bearer(child)).json()["choices"]
    second = next(p["link"] for p in choices if p["link"]["family"] == str(home))
    first = next(
        p["link"]
        for p in choices
        if p["link"]["family"] != str(home) and p["link"]["publicId"] == second["publicId"]
    )
    offer = {
        "key": str(uuid4()),
        "action": "offer",
        "title": "第二个家收拾书桌",
        "peer": [second],
        "cents": 0,
    }
    assert client.post(path, headers=bearer(parent), json=offer).status_code == 200
    assert (
        client.post(
            path, headers=bearer(child), json=offer | {"action": "accept", "peer": [first]}
        ).status_code
        == 409
    )
    assert not client.get(path, headers=bearer(other)).json()["tasks"]
    with engine.begin() as c:
        c.execute(text("delete from memberships where family_id=:h"), {"h": home})
        c.execute(text("delete from families where family_id=:h"), {"h": home})
    assert not client.get(path, headers=bearer(child)).json()["tasks"]
    assert client.post(path, headers=bearer(parent), json=offer).status_code == 409
    for years in (6, 13, 14, 7):
        with engine.begin() as c:
            c.execute(
                text(
                    "update child_origins set birth_date=current_date-make_interval(years=>:y) where child_id=:k"
                ),
                {"y": years, "k": kid},
            )
        assert [r["schoolAge"] for r in board(child)["assistance"]] == [7 <= years < 14] * 2
    with engine.begin() as c:
        c.execute(
            text(
                "update child_managers set suspended_at=clock_timestamp() where child_id=:k and role='joint'"
            ),
            {"k": kid},
        )
    assert board(child)["assistance"] == [r for r in scope if r["role"] == "primary"]
    with engine.begin() as c:
        c.execute(
            text("update child_managers set suspended_at=null where child_id=:k and role='joint'"),
            {"k": kid},
        )
    assert board(child)["assistance"] == scope
    options = board(child)["readers"]
    assert len(options) == 2
    excerpt = "/v1/excerpts"
    target = next(r for r in options if r["publicId"] == parent["profile"]["yangyangId"])
    from .test_family_gift import exercise_letters

    exercise_letters(client, child, parent, other, target)
    from base64 import b64decode, b64encode
    from io import BytesIO

    from PIL import Image

    png = BytesIO()
    Image.new("RGB", (8, 8), (23, 46, 89)).save(png, "PNG")
    photo = b64encode(png.getvalue()).decode("ascii")
    mixed = item | {
        "record": str(uuid4()),
        "payload": json.dumps(
            data | {"body": "私人目标\n露营安排\n未来信", "photo": photo, "readingNote": False}
        ),
    }
    assert (
        client.put(
            root, headers=bearer(child), json={"importing": False, "items": [mixed]}
        ).status_code
        == 200
    )
    share = {
        "ticket": str(uuid4()),
        "record": mixed["record"],
        "version": 1,
        "paragraph": 1,
        "text": "露营安排",
        "reader": target,
    }

    def request(user, action, body):
        return client.post(excerpt + "/" + action, headers=bearer(user), json=body)

    def check_ticket(user):
        return request(user, "open", {"ticket": share["ticket"]})

    for bad in ({"version": 2}, {"paragraph": 0}, {"reader": target | {"family": str(uuid4())}}):
        assert request(child, "send", share | bad).status_code == 409
    for _ in range(2):
        assert request(child, "send", share).status_code == 200
    permissions = "/v1/family-permissions"

    def rows(user):
        response = client.get(permissions, headers=bearer(user))
        assert response.status_code == 200
        assert "私人目标" not in response.text
        return response.json()["items"]

    mine = rows(child)
    private = key | {
        "record": str(uuid4()),
        "version": 0,
        "payload": json.dumps(
            json.loads(payload)
            | {
                "author": parent["profile"]["yangyangId"],
                "title": "家长私人标题",
                "body": "家长私人内容",
            }
        ),
    }
    assert (
        client.put(
            root, headers=bearer(parent), json={"importing": False, "items": [private]}
        ).status_code
        == 200
    )
    # The complete response must stay identical, including all counts.
    assert rows(child) == mine
    assert any(x["kind"] == "近况片段" for x in mine)
    manager = next(
        x
        for x in mine
        if x["kind"] == "家长协助"
        and x["family"] == target["family"]
        and x["name"] == target["nickname"]
    )
    adjustment = {"revision": 0, "token": manager["token"], "adjust": True}
    assert client.post(permissions, headers=bearer(other), json=adjustment).status_code == 409
    for adjust in (False, True, True):
        assert (
            client.post(
                permissions,
                headers=bearer(child),
                json=dict(adjustment, revision=int(adjust), adjust=adjust),
            ).status_code
            == 200
        )
    assert sum(x["adjust"] for x in rows(parent)) == 1
    assert check_ticket(parent).status_code == 200
    keep = dict(adjustment, revision=2, adjust=False)
    assert client.post(permissions, headers=bearer(child), json=keep).status_code == 200
    assert (
        client.post(
            permissions, headers=bearer(child), json=dict(adjustment, revision=1)
        ).status_code
        == 409
    )
    assert not any(x["adjust"] for x in rows(parent))
    source_key = key | {"record": mixed["record"]}
    own = client.post(root + "/read", headers=bearer(child), json=source_key)
    decoded = json.loads(own.json()["payload"])
    assert decoded["body"] == "私人目标\n露营安排\n未来信"
    raw = b64decode(decoded["photo"], validate=True)
    assert raw == png.getvalue()
    with Image.open(BytesIO(raw)) as picture:
        assert picture.getpixel((0, 0)) == (23, 46, 89)
    for user in (parent, other):
        denied = client.post(root + "/read", headers=bearer(user), json=source_key)
        missing = client.post(
            root + "/read", headers=bearer(user), json=key | {"record": str(uuid4())}
        )
        assert denied.status_code == missing.status_code == 404
        assert denied.json() == missing.json()
        assert photo not in denied.text and "私人目标" not in denied.text
    inbox = client.get(excerpt, headers=bearer(parent))
    assert inbox.headers["cache-control"] == "no-store"
    assert inbox.json() == {"sent": [], "received": [{"ticket": share["ticket"], "artist": "豆豆"}]}

    def review(user, family=None):
        response = client.post(
            excerpt + "/review", headers=bearer(user), json={"family": family or ""}
        )
        assert response.status_code == 200
        assert response.headers["cache-control"] == "no-store"
        assert photo not in response.text and "私人目标" not in response.text
        return response.json()

    # A second family with the same label and recipient must not inherit this grant.
    twin = str(uuid4())
    with engine.begin() as c:
        c.execute(
            text("insert into families(family_id,name) values (:id,:name)"),
            {"id": twin, "name": target["home"]},
        )
        c.execute(
            text("""insert into memberships(family_id,person_id,manages_roster)
            select :id,person_id,true from memberships where member_ref=:ref"""),
            {"id": twin, "ref": target["parentMember"]},
        )
    assert not review(parent, twin)["recap"]
    with engine.begin() as c:
        c.execute(text("delete from memberships where family_id=:id"), {"id": twin})
        c.execute(text("delete from families where family_id=:id"), {"id": twin})
    assert not review(parent)["recap"]
    assert review(other, target["family"]) == {"history": [], "recap": []}
    assert review(child)["history"] == [
        {
            "record": mixed["record"],
            "ticket": share["ticket"],
            "reader": target,
            "text": "露营安排",
            "active": True,
        }
    ]
    assert review(parent, target["family"]) == {
        "history": [],
        "recap": [{"artist": "豆豆", "home": target["home"], "text": "露营安排"}],
    }
    assert not board(parent)["received"]
    assert check_ticket(other).status_code == 404
    assert check_ticket(parent).json() == {"text": "露营安排"}
    with engine.begin() as c:
        c.execute(
            text(
                "update memberships set calendar=json_build_object('test',true) where member_ref=:m"
            ),
            {"m": target["parentMember"]},
        )
    assert check_ticket(parent).json() == {"text": "露营安排"}
    old = {"ticket": share["ticket"]}
    assert request(parent, "revoke", old).status_code == 404
    for _ in range(2):
        assert request(child, "revoke", old).status_code == 200
    assert not review(parent, target["family"])["recap"]
    assert not review(child)["history"][0]["active"]
    assert request(child, "send", share).status_code == 409
    share["ticket"] = str(uuid4())
    assert request(child, "send", share).status_code == 200
    assert request(parent, "open", old).status_code == 404
    for state in ("suspended", "verified"):
        with engine.begin() as c:
            c.execute(
                text(
                    "update guardian_verifications set state=:state where child_id=:k and account_id=(select account_id from child_managers where authorization_ref=:a)"
                ),
                {"state": state, "k": kid, "a": target["authorization"]},
            )
        assert check_ticket(parent).status_code == 404
        assert not review(parent, target["family"])["recap"]
    assert target in board(child)["readers"]
    edited = mixed | {"version": 1, "payload": json.dumps(data | {"body": "私人目标\n换过的段落"})}
    assert (
        client.put(
            root, headers=bearer(child), json={"importing": False, "items": [edited]}
        ).status_code
        == 200
    )
    assert request(child, "send", share | {"ticket": str(uuid4())}).status_code == 409
    assert all(not row["text"] for row in review(child)["history"])
    commands = [
        {"record": note, "version": 1, "revision": 0, "reader": [reader]} for reader in options
    ]
    assert not any(board(u)["received"] for u in family + [parent])
    post(client, parent, works, commands[0], 409)
    post(client, child, works, commands[0] | {"version": 2}, 409)

    def send(command):
        return client.post(works, headers=bearer(child), json=command).status_code

    # Simulate an old generic share that has no local recipients metadata on this device.
    with engine.begin() as c:
        c.execute(
            text("""insert into life_copies(sender,recipient,record,version,content)
                       values (:childMember,:parentMember,:record,0,'旧副本')"""),
            options[0] | {"record": note},
        )
    assert send(commands[1]) == 409
    assert not board(child)["sent"]
    assert any(
        s["record"] == note and not s["stopped"]
        for s in client.get("/v1/life", headers=bearer(child)).json()["shares"]
    )
    post(client, child, "/v1/life/stop", {"record": note, "author": vote["target"]})
    with ThreadPoolExecutor(2) as pool:
        statuses = list(pool.map(send, commands))
    assert sorted(statuses) == [200, 409]
    sent = commands[statuses.index(200)]
    assert send(sent) == 200
    generic = {
        "record": note,
        "author": vote["target"],
        "family": options[0]["family"],
        "rosterVersion": options[0]["roster"],
        "readers": [{"publicId": options[0]["publicId"]}],
        "content": "迟到的通用分享",
        "version": 0,
        "shareGeneration": 1,
    }
    denied = client.post("/v1/life", headers=bearer(child), json=generic)
    assert denied.status_code == 409 and denied.json()["code"] == "work_changed"
    assert client.get("/v1/life", headers=bearer(child)).json()["workGrants"] == [{"record": note}]
    assert "workGrants" not in client.get("/v1/life", headers=bearer(parent)).json()
    assert sum(len(board(u)["received"]) for u in [parent, other]) == 1
    privacy = "/v1/child-privacy"

    def grants(user):
        reply = client.get(privacy, headers=bearer(user))
        assert reply.status_code == 200
        assert "小熊去旅行" not in reply.text
        return reply.json()["grants"]

    recipient, outsider = (parent, other) if board(parent)["received"] else (other, parent)
    separate = share | {
        "record": note,
        "paragraph": 0,
        "text": "小熊去旅行",
        "ticket": str(uuid4()),
        "reader": sent["reader"][0],
    }
    assert request(child, "send", separate).status_code == 200
    assert request(child, "revoke", {"ticket": separate["ticket"]}).status_code == 200
    assert board(recipient)["received"][0]["title"] == "读书笔记"
    shared_work = next(x for x in rows(child) if x["kind"] == "日记作品")
    assert "读书笔记" in shared_work["scope"]
    assert not any(x["share"] for x in rows(recipient))

    grant = next(g for g in grants(recipient) if g["kind"] == "日记作品")
    assert grant["title"] == "读书笔记"
    assert not any(g["kind"] == "日记作品" for g in grants(outsider))
    post(client, outsider, privacy, grant, 409)
    post(client, recipient, privacy, grant | {"token": "stale"}, 409)
    post(client, recipient, privacy, grant)
    assert not board(recipient)["received"]
    assert not any(g["kind"] == "日记作品" for g in grants(child))
    stop = sent | {"revision": 1, "reader": []}
    assert send(stop) == send(stop) == 200
    assert send(sent) == 409
    assert "workGrants" not in client.get("/v1/life", headers=bearer(child)).json()
    assert not any(board(u)["received"] for u in [parent, other])
    mom = next(r for r in options if r["publicId"] == parent["profile"]["yangyangId"])
    assert send(sent | {"revision": 2, "reader": [mom]}) == 200
    post(client, recipient, privacy, grant, 409)
    check_reading(client, child, parent, engine, kid)
    check_allowance(client, child, other, parent, next(r for r in options if r != mom), engine, kid)
    plans, act, invite = check_weekend(
        client, child, parent, other, family, mom, surfaces, root, engine, monkeypatch
    )
    assert send(stop) == 409
    assert board(parent)["received"] == [
        {"artist": "豆豆", "title": "读书笔记", "body": "小熊去旅行"}
    ]
    assert not any(board(u)["received"] for u in family)
    assert send(sent | {"revision": 3, "reader": options}) == 422
    for version, patch in enumerate([{"body": "新版"}, {"trashedAt": 123}, {}], start=1):
        edited = item | {"version": version, "payload": json.dumps(data | patch)}
        assert (
            client.put(
                root, headers=bearer(child), json={"importing": False, "items": [edited]}
            ).status_code
            == 200
        )
        assert not board(parent)["received"]
    assert send(stop | {"revision": 3}) == 200
    assert send(sent | {"revision": 4, "version": 4, "reader": [mom]}) == 200
    with engine.begin() as c:
        c.execute(
            text(
                "update guardian_verifications set state='suspended',version=version+1 where child_id=:k and account_id=:a"
            ),
            {"k": kid, "a": a},
        )
    assert not board(parent)["received"]
    assert not plans(parent) and not plans(child)
    assert act(child, invite) == 409
    assert board(child)["assistance"] == scope
    assert send(stop | {"revision": 5, "version": 4}) == 200
    assert send(sent | {"revision": 6, "version": 4, "reader": [mom]}) == 409
    with engine.begin() as c:
        c.execute(
            text(
                "update guardian_verifications set state='verified',version=version+1 where child_id=:k and account_id=:a"
            ),
            {"k": kid, "a": a},
        )

    monkeypatch.delenv("YY_MOCK_ADULT_IDS", raising=False)
    assert not client.get("/v1/preference-policy", headers=bearer(parent)).json()["allowed"]
    ids = [u["profile"]["yangyangId"] for u in (parent, child)]
    monkeypatch.setenv("YY_MOCK_ADULT_IDS", ",".join(ids))
    for user, allowed in ((child, False), (parent, True)):
        policy = client.get("/v1/preference-policy", headers=bearer(user)).json()
        assert policy == {"owner": user["profile"]["yangyangId"], "allowed": allowed}
    # Chat eligibility is independent of the old preference test allowlist.
    monkeypatch.delenv("YY_MOCK_ADULT_IDS")
    for user, eligible in ((child, False), (parent, True)):
        chat = client.get("/v1/me/chat-eligibility", headers=bearer(user))
        assert chat.json() == {"owner": user["profile"]["yangyangId"], "eligible": eligible}
    assert client.get("/v1/me/chat-eligibility").status_code == 401
    assert client.post("/v1/recover/review", json={"publicId": vote["target"]}).status_code == 404
    assert client.get("/v1/me", headers=bearer(parent)).json() == parent["profile"]
    # 模拟升级前已绑定原档案但没有手机号的儿童账号。
    with engine.begin() as c:
        c.execute(
            text("update accounts set phone_key=null where public_id=:id"), {"id": vote["target"]}
        )
    assert client.get("/v1/me", headers=bearer(child)).status_code == 401
    assert client.get(URL, headers=bearer(parent)).json()["legacy"][0]["authorization"] == ref
    issued = post(client, parent, URL, {"authorization": ref})
    form = body | {"ref": issued["ref"], "code": issued["code"]}
    assert (
        client.post(URL + "/accept", json=form | {"password": "wrong-password"}).status_code == 401
    )
    assert (
        client.post(URL + "/accept", json=form | {"phone": credentials(7311)["phone"]}).status_code
        == 409
    )
    assert client.post(URL + "/accept", json=form).json()["target"] == vote["target"]
    vote["ref"] = issued["ref"]
    assert post(client, parent, URL + "/review", vote)["status"] == "waiting"
    assert post(client, other, URL + "/review", vote)["status"] == "bound"
    assert client.get("/v1/me", headers=bearer(child)).status_code == 401
    with engine.begin() as c:
        assert (
            c.execute(text("select * from child_managers where child_id=:k"), {"k": kid}).all()
            == before
        )
        assert c.execute(entries, {"k": kid}).one() == original
        assert tuple(c.execute(counts, {"f": f}).one()) == (7, 7)
    for n, user in [(7399, child), (7311, parent)]:
        result = client.post("/v1/sessions", json=login if n == 7399 else credentials(n)).json()
        assert not result["created"] and result["profile"] == user["profile"]

    assert growth()["teeth"] == teeth
    new_phone = credentials(7398)["phone"]
    assert (
        post(
            client,
            client.post("/v1/sessions", json=login).json(),
            "/v1/me/phone",
            {"phone": new_phone, "password": body["password"]},
        )
        == child["profile"]
    )
    assert (
        client.post("/v1/sessions", json=login | {"phone": new_phone}).json()["profile"]
        == child["profile"]
    )
    assert growth()["teeth"] == teeth


def test_phone_paths_and_stale_authority(client, engine):

    for index, mode in enumerate(["new", "existing", "conflict", "changed"]):
        n = 8600 + index * 10
        parent = register(client, n)
        post(client, parent, SOLO, permit(engine, parent))
        ref = client.get("/v1/home-joins", headers=bearer(parent)).json()["choices"][0][
            "authorization"
        ]
        form = {"authorization": ref}
        post(client, parent, URL, form, 409)
        with engine.begin() as c:
            a = actor_id(c, parent)
            kid = c.scalar(
                text("select child_id from child_managers where account_id=:a"), {"a": a}
            )
            verify(c, kid, a)
            c.execute(
                text(
                    "update child_origins set birth_date=current_date-interval '6 years' where child_id=:k"
                ),
                {"k": kid},
            )
        post(client, parent, URL, form, 409)
        with engine.begin() as c:
            c.execute(
                text(
                    "update child_origins set birth_date=current_date-interval '14 years' where child_id=:k"
                ),
                {"k": kid},
            )
        issued = post(client, parent, URL, form)
        existing = mode in ("existing", "conflict")
        if existing:
            account = register(client, n + 1)
            with engine.begin() as c:
                target = actor_id(c, account)
                if mode == "existing":
                    c.execute(
                        text("update people set account_id=null where account_id=:a"),
                        {"a": target},
                    )
        proof = credentials(n + 1)
        body = {
            "ref": issued["ref"],
            "code": issued["code"],
            "password": proof["password"],
            "phone": proof["phone"],
            "existing": existing,
            "consent": True,
        }
        assert client.post(URL + "/accept", json=body | {"consent": False}).status_code == 409
        if existing:
            assert (
                client.post(URL + "/accept", json=body | {"password": "wrong-password"}).status_code
                == 401
            )
        result = client.post(URL + "/accept", json=body)
        if mode == "conflict":
            assert result.json()["code"] == "profile_conflict"
            continue
        assert result.status_code == 200, result.text
        vote = {"ref": issued["ref"], "target": result.json()["target"], "approve": True}
        if existing:
            assert vote["target"] == account["profile"]["yangyangId"]
        if mode == "changed":
            with engine.begin() as c:
                c.execute(
                    text("update guardian_verifications set version=version+1 where child_id=:k"),
                    {"k": kid},
                )
            post(client, parent, URL + "/review", vote, 409)
        else:
            assert post(client, parent, URL + "/review", vote)["status"] == "bound"
            result = client.post("/v1/sessions", json=proof).json()
            assert result["profile"]["yangyangId"] == vote["target"]


def check_weekend(client, child, parent, other, family, mom, surfaces, root, engine, monkeypatch):
    path = "/v1/weekend"

    def plans(user):
        return client.get(path, headers=bearer(user)).json()["tasks"]

    def act(user, cmd):
        return client.post(path, headers=bearer(user), json=cmd).status_code

    from datetime import UTC, datetime, timedelta

    now = datetime.now(UTC)
    day = now + timedelta(days=12 - now.weekday())
    start = int(day.replace(hour=2, minute=0, second=0, microsecond=0).timestamp() * 1000)
    invite = {
        "task": str(uuid4()),
        "peer": mom,
        "wish": "去图书馆",
        "start": start,
        "revision": 0,
        "action": "invite",
    }
    private = [
        {
            "kind": "todos",
            "record": str(uuid4()),
            "version": 0,
            "payload": json.dumps(
                {
                    "title": title,
                    "due_ms": start,
                    "mine": start - 86400000 if "练字" in title else 0,
                    "peer": 0,
                    "past": "",
                    "deleted_ms": 0,
                    "days": 30,
                },
                ensure_ascii=False,
            ),
        }
        for title in ["私人目标：每天练字", "私人待办：给花浇水"]
    ]
    assert (
        client.put(
            root, headers=bearer(child), json={"items": private, "importing": False}
        ).status_code
        == 200
    )
    snapshot = surfaces(bearer(child))
    assert act(child, invite | {"peer": mom | {"family": str(uuid4())}}) == 409
    assert act(child, invite) == act(child, invite) == 200
    assert not plans(other) and not plans(family[-1])
    yes = invite | {"action": "accept", "revision": 1}
    assert act(other, yes) == act(child, yes) == 409
    assert act(parent, yes) == 200
    assert act(child, invite | {"task": str(uuid4()), "wish": "去公园"}) == 200
    camp = invite | {"task": str(uuid4()), "wish": "露营"}
    assert act(child, camp | {"wish": "露营 · 吉他"}) == 409
    assert act(child, camp) == 200
    assert plans(parent)[-1]["state"] == "pending"
    assert act(child, camp | {"action": "cancel", "revision": 1}) == 200
    assert act(parent, camp | {"action": "accept", "revision": 1}) == 409
    assert plans(parent)[-1]["state"] == "cancelled"
    untouched = plans(child)[1]
    move = invite | {"action": "move", "revision": 2, "start": start + 86400000}
    with ThreadPoolExecutor(2) as pool:
        codes = list(pool.map(lambda d: act(child, d), [move, move | {"start": start + 3600000}]))
    assert sorted(codes) == [200, 409]
    pending = plans(parent)[0]
    assert pending["start"] == start
    agree = yes | {"revision": 3, "start": pending["proposal"]}
    assert act(parent, agree) == act(parent, agree) == 200
    for user in [parent, child]:
        updated, second, cancelled = plans(user)
        assert cancelled["wish"] == "露营"
        assert updated["task"] == invite["task"] and updated["start"] == agree["start"]
        assert second["task"] == untouched["task"] and second["revision"] == 1
    applied = move | {"start": pending["proposal"]}
    assert act(child, applied) == 200
    assert plans(child)[1] == untouched
    assert snapshot == surfaces(bearer(child))
    for private_item in private:
        ref = {k: private_item[k] for k in ("kind", "record")}
        assert post(client, child, root + "/read", ref)["payload"] == private_item["payload"]
        post(client, parent, root + "/read", ref, 404)
    assert "练字" not in str(plans(parent))
    for rev, who, action in [(4, parent, "decline"), (6, child, "withdraw")]:
        assert act(child, move | {"revision": rev, "start": start}) == 200
        assert act(who, invite | {"revision": rev + 1, "action": action}) == 200
        assert plans(parent)[0]["start"] == agree["start"] and not plans(child)[0]["proposal"]
    assert act(child, move | {"revision": 8, "start": start}) == 200
    assert act(child, applied) == 409
    with monkeypatch.context() as clock:
        clock.setattr("yangyang.family.weekend.time", lambda: start / 1000 + 1)
        assert act(parent, yes | {"revision": 9}) == 409
        assert act(child, invite | {"revision": 9, "action": "withdraw"}) == 200
        assert plans(parent)[0]["start"] == agree["start"]
    assert act(child, move | {"revision": 10, "start": start}) == 200
    second_home = uuid4()
    with engine.begin() as c:
        c.execute(
            text("insert into families(family_id,name) values (:id,'第二个家')"),
            {"id": second_home},
        )
        c.execute(
            text("""insert into memberships(family_id,person_id,manages_roster)
            select :id,person_id,false from memberships where member_ref in (:childMember,:parentMember)"""),
            mom | {"id": second_home},
        )
    second_peer = next(
        p
        for p in client.get(path, headers=bearer(child)).json()["choices"]
        if p["family"] == str(second_home)
    )
    assert act(parent, yes | {"revision": 11, "peer": second_peer}) == 409
    assert all(t["peer"]["family"] == mom["family"] for t in plans(parent))
    with engine.begin() as c:
        c.execute(text("delete from memberships where family_id=:id"), {"id": second_home})
        c.execute(text("delete from families where family_id=:id"), {"id": second_home})
    return plans, act, invite


def test_weekend_guard(engine, monkeypatch):
    """Exercise the migration guard without running DDL on populated tables."""
    from importlib import import_module

    import pytest

    migration = import_module("migrations.versions.0109_weekends")
    with engine.connect() as conn:
        conn.execute(
            text("""insert into weekends(task,child,parent,data)
        values(gen_random_uuid(),gen_random_uuid(),gen_random_uuid(),'{}')""")
        )
        monkeypatch.setattr(migration.op, "get_bind", lambda: conn)
        monkeypatch.setattr(migration.op, "drop_table", lambda *_: pytest.fail("unexpected DDL"))
        with pytest.raises(RuntimeError, match="周末待办"):
            migration.downgrade()


def check_allowance(client, child, parent, other, mom, engine, kid):
    path = "/v1/allowance"

    def act(user, data):
        return client.post(path, headers=bearer(user), json=data)

    def view(user):
        return client.get(path, headers=bearer(user)).json()

    def books(u):
        return client.get("/v1/expenses", headers=bearer(u)).json()["books"]

    from .test_families import ACCEPT, send

    partner = register(client, 8731)
    assert (
        client.post(ACCEPT, json=send(client, parent, partner), headers=bearer(partner)).status_code
        == 200
    )
    book = books(parent)[0]
    purchase = {
        "author": book["owner"],
        "relation": book["relation"],
        "operation": str(uuid4()),
        "label": "私人车票",
        "cents": 101,
        "ownPaid": 101,
        "peerPaid": 0,
        "beneficiary": "self",
        "uses": [{"label": "车票", "cents": 101}],
    }
    assert client.post("/v1/expenses", headers=bearer(parent), json=purchase).status_code == 200
    before = [books(parent), books(child)]
    assert "私人车票" in str(before[0]) and "私人车票" not in str(before[1])
    assert client.post("/v1/expenses", headers=bearer(child), json=purchase).status_code == 404
    task = {"key": str(uuid4()), "peer": [mom], "action": "offer", "title": "扫地", "cents": 0}
    assert act(parent, task).status_code == 200
    assert act(parent, task).status_code == 200
    assert act(other, task).status_code == 409
    assert act(parent, task | {"action": "accept"}).status_code == 409
    assert act(child, task | {"action": "decline"}).status_code == 200
    assert act(child, task | {"action": "accept"}).status_code == 409
    task["key"] = str(uuid4())
    for user, action in [
        (child, "offer"),
        (parent, "accept"),
        (child, "done"),
        (parent, "confirm"),
    ]:
        assert act(user, task | {"action": action}).status_code == 200
    assert view(child)["entries"] == view(parent)["entries"] == []
    assert [books(parent), books(child)] == before
    assert act(parent, task | {"action": "confirm"}).status_code == 200
    assert view(child)["stars"] == 1
    (medal,) = view(child)["memories"]
    assert medal["title"] == "扫地" and not view(parent)["memories"]

    def memory(user, action, revision, **overrides):
        body = {
            "key": task["key"],
            "peer": mom,
            "year": medal["year"],
            "kind": "家务勋章",
            "revision": revision,
            "action": action,
        }
        return client.post(
            "/v1/growth-memory", headers=bearer(user), json=body | overrides
        ).status_code

    assert memory(parent, "pick", 0) == memory(other, "pick", 0) == 409
    assert memory(child, "pick", 0, year=medal["year"] - 1) == 409
    assert memory(child, "pick", 0, peer=mom | {"family": str(uuid4())}) == 409
    assert memory(child, "share", 0) == 409
    assert memory(child, "pick", 0) == 200
    assert not view(parent)["memories"]
    assert memory(child, "remove", 1) == 200
    assert memory(child, "pick", 2) == 200
    assert memory(child, "share", 1) == 409
    assert memory(child, "share", 3) == 200
    assert len(view(parent)["memories"]) == 1
    assert memory(child, "remove", 4) == 200
    assert not view(parent)["memories"]
    assert memory(child, "pick", 5) == memory(child, "share", 6) == 200
    race = task | {"key": str(uuid4())}
    assert act(parent, race).status_code == 200
    with ThreadPoolExecutor(2) as pool:
        assert sorted(
            pool.map(lambda a: act(child, race | {"action": a}).status_code, ["accept", "decline"])
        ) == [200, 409]
    assert not view(other)["tasks"]
    assert act(child, task | {"peer": [mom | {"family": str(uuid4())}]}).status_code == 409
    for action in ["income", "expense", "wish"]:
        entry = {"key": str(uuid4()), "action": action, "peer": [], "title": "书", "cents": 101}
        for bad in [0, -1, 1.2, True, "1", 1000000000]:
            assert act(child, entry | {"cents": bad}).status_code == 422
        with ThreadPoolExecutor(2) as pool:
            assert list(
                pool.map(lambda _, entry=entry: act(child, entry).status_code, range(2))
            ) == [200, 200]
        assert act(child, entry).status_code == 200
        assert act(child, entry | {"cents": 102}).status_code == 409
    assert len(view(child)["entries"]) == 3
    assert view(parent)["entries"] == []

    assert [books(parent), books(child)] == before
    with engine.begin() as c:
        c.execute(
            text("update child_managers set suspended_at=now() where child_id=:k and role='joint'"),
            {"k": kid},
        )
    assert view(child)["stars"] == 1
    assert not view(child)["memories"] and not view(parent)["memories"]
    assert not view(child)["tasks"] and not view(parent)["tasks"]
    assert len(view(child)["entries"]) == 3 and not view(other)["entries"]
    assert act(child, task).status_code == 409
    with engine.begin() as c:
        c.execute(text("update child_managers set suspended_at=null where child_id=:k"), {"k": kid})

    assert not view(parent)["memories"]
    assert view(child)["memories"][0]["state"] == "available"


def test_allowance_guard(engine, monkeypatch):
    from importlib import import_module

    import pytest

    migration = import_module("migrations.versions.0113_allowance")
    with engine.connect() as conn:
        monkeypatch.setattr(migration.op, "get_bind", lambda: conn)
        monkeypatch.setattr(migration.op, "drop_table", lambda *_: pytest.fail("unexpected DDL"))
        for parent, action in [(None, "income"), (uuid4(), "offer")]:
            with conn.begin():
                assert conn.scalar(text("select version_num from alembic_version")) == "0148"
                # Use a transaction-local empty table so no other test can mask a missing guard.
                conn.execute(
                    text(
                        "create temporary table chore_agreements (like chore_agreements including defaults) on commit drop"
                    )
                )
                row = {
                    "key": uuid4(),
                    "child": uuid4(),
                    "parent": parent,
                    "data": json.dumps({"action": action, "cents": 0 if parent else 101}),
                }
                conn.execute(
                    text(
                        "insert into chore_agreements(key,child,parent,data) values(:key,:child,:parent,:data)"
                    ),
                    row,
                )
                stored = text("select key,child,parent,data from chore_agreements")
                before = conn.execute(stored).one()
                with pytest.raises(RuntimeError, match="不能降级有家务或零花钱的库"):
                    migration.downgrade()
                with pytest.raises(RuntimeError, match="成长回忆"):
                    import_module("migrations.versions.0114_growth").downgrade()
                assert conn.execute(stored).one() == before


def check_reading(client, child, parent, engine, kid):
    url = "/v1/reading-plan"
    headers = bearer(child)

    def save(data):
        return client.post(url, headers=headers, json=data)

    assert client.get(url, headers=bearer(parent)).status_code == 409
    view = client.get(url, headers=headers).json()
    assert view["plans"] == []
    data = {
        "operation": str(uuid4()),
        "action": "solo",
        "title": "纸船",
        "page": 5,
        "slot": "",
        "revision": view["revision"],
    }
    assert save(data | {"draft": "私人草稿", "question": "私人提问"}).status_code == 422
    solo = save(data).json()
    assert save(data).json() == solo
    # Pre-shelf entries omitted edition entirely. A retry must not count twice.
    with engine.begin() as conn:
        assert (
            conn.execute(
                text("""
                UPDATE personal_schedules SET data=(data::jsonb #- '{reading,0,edition}')::json
                WHERE owner=(SELECT account_id FROM people WHERE person_id=:kid)
                AND data->'reading'->0->>'operation'=:op
            """),
                {"kid": kid, "op": data["operation"]},
            ).rowcount
            == 1
        )
    solo = client.get(url, headers=headers).json()
    assert save(data).json() == solo
    joint = save(
        data | {"operation": str(uuid4()), "action": "joint", "revision": solo["revision"]}
    ).json()
    assert {"title": "纸船", "edition": "", "page": 5, "solo": 1, "joint": 1} in joint["books"]
    plan = data | {
        "operation": str(uuid4()),
        "action": "plan",
        "slot": "2099-01-02 00:10",
        "revision": joint["revision"],
    }
    assert save(plan | {"revision": solo["revision"]}).status_code == 409
    assert save(plan | {"page": 6}).status_code == 409
    assert client.get(url, headers=headers).json() == joint
    assert client.post(url, headers=bearer(parent), json=plan).status_code == 409
    semester = {
        "operation": str(uuid4()),
        "course": "",
        "title": "跨日",
        "first": "2099-01-01 23:30",
        "end": "2099-01-01",
    }
    assert (
        client.post("/v1/me/cards/lessons/schedule", headers=headers, json=semester).status_code
        == 204
    )
    assert save(plan).status_code == 409
    plan["revision"] = client.get(url, headers=headers).json()["revision"]
    assert save(plan).status_code == 409
    plan["slot"] = "2099-01-02 00:30"
    with ThreadPoolExecutor(2) as pool:
        results = list(pool.map(save, [plan, plan]))
    assert all(r.status_code == 200 for r in results)
    result = save(plan).json()
    assert len(result["plans"]) == 1 and result["books"] == joint["books"]
    assert save(plan | {"slot": "2099-01-02 03:00"}).status_code == 409
    assert (
        save(plan | {"operation": str(uuid4()), "revision": result["revision"]}).status_code == 409
    )
    assert any(b["page"] == 0 for b in result["books"])
    with engine.begin() as c:
        c.execute(
            text("update guardian_verifications set valid_until=now() where child_id=:k"),
            {"k": kid},
        )
    try:
        own = client.get(url, headers=headers).json()
        assert own["plans"] == result["plans"]
        assert [b["title"] for b in own["books"]] == ["纸船"]
        assert client.get(url, headers=bearer(parent)).status_code == 409
        fresh = plan | {
            "slot": "2099-01-02 03:00",
            "operation": str(uuid4()),
            "revision": result["revision"],
        }
        assert save(fresh).status_code == 409
        assert save(fresh | {"revision": own["revision"]}).status_code == 200
        for edition, page in [("甲", 15), ("乙", 8), ("甲", 2)]:
            view = client.get(url, headers=headers).json()
            versioned = save(
                data
                | {
                    "operation": str(uuid4()),
                    "edition": edition,
                    "page": page,
                    "revision": view["revision"],
                }
            ).json()
        assert [(b["edition"], b["page"], b["solo"]) for b in versioned["books"]] == [
            ("", 5, 1),
            ("甲", 2, 2),
            ("乙", 8, 1),
        ]
        assert not client.get("/v1/bookshelf", headers=headers).json()["books"]
    finally:
        with engine.begin() as c:
            c.execute(
                text("update guardian_verifications set valid_until=null where child_id=:k"),
                {"k": kid},
            )


def test_annual_selection_guard(engine, monkeypatch):
    from importlib import import_module

    import pytest

    migration = import_module("migrations.versions.0114_growth")
    with engine.begin() as conn:
        monkeypatch.setattr(migration.op, "get_bind", lambda: conn)
        for name in ("chore_agreements", "study_clocks", "annual_selections"):
            conn.execute(text(f"create temporary table {name} (like {name}) on commit drop"))
        conn.execute(
            text("""insert into annual_selections values
            ('专注',gen_random_uuid(),gen_random_uuid(),gen_random_uuid(),2,'shared')""")
        )
        stored = text("select * from annual_selections")
        before = conn.execute(stored).one()
        with pytest.raises(RuntimeError, match="年度回忆"):
            migration.downgrade()
        assert conn.execute(stored).one() == before
        assert conn.scalar(text("select version_num from alembic_version")) == "0148"
