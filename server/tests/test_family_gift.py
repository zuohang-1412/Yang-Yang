from dataclasses import replace

import pytest

from yangyang.family.gift import Consent, Source, review


def test_group_and_joint_author_require_distinct_transfer_consent():
    source = Source(
        "family",
        "digest",
        "author",
        "recorder",
        "2026-01-01",
        frozenset({"brother", "sister"}),
        frozenset({"coauthor"}),
    )
    votes = {
        p: Consent("family", "digest", "target", p, "transfer", 1)
        for p in ("author", "recorder", "brother", "sister", "coauthor")
    }
    stamp = review(source, "family", "target", votes)
    assert stamp
    for person, vote in votes.items():
        for right in ("view", "download", "export", "revoked"):
            with pytest.raises(PermissionError):
                review(source, "family", "target", {**votes, person: replace(vote, right=right)})
        with pytest.raises(PermissionError):
            review(
                source,
                "family",
                "target",
                {**votes, person: votes["author"]} if person != "author" else {},
            )
    for family, target in (("other", "target"), ("family", "other")):
        with pytest.raises(PermissionError):
            review(source, family, target, votes)
    votes["sister"] = replace(votes["sister"], revision=3)
    assert review(source, "family", "target", votes) != stamp


def test_saved_selection_rechecks_joint_author(client, engine):
    from .support import bearer
    from .test_care_grants import bootstrap

    a, b, _ = bootstrap(client, engine, 7365)
    url = "/v1/gifts"

    def board(user):
        return client.get(url, headers=bearer(user)).json()["items"]

    def act(user, status=200, **args):
        res = client.post(url, headers=bearer(user), json=base | args)
        assert res.status_code == status, res.text
        return res.json()

    people = client.get("/v1/rosters", headers=bearer(a)).json()["items"][0]
    child = next(m["ref"] for m in people["people"] if m["child"])
    peer = next(m["ref"] for m in people["people"] if m["name"] == b["profile"]["nickname"])
    base = {"family": people["familyId"], "recipient": child, "digest": "a" * 64}
    act(a, action="register", kind="家书", occurred="2025-04-01", people=[{"ref": peer}])
    base["creator"] = board(a)[0]["creator"]
    assert not board(a)[0]["ready"]
    act(a, action="allow", stamp=board(a)[0]["stamp"])
    assert not board(a)[0]["ready"]
    act(b, action="allow", stamp=board(b)[0]["stamp"])
    item = board(a)[0]
    assert item["ready"] and not item["bound"]
    act(a, action="preview", stamp=item["stamp"])
    act(a, 409, action="confirm", stamp=item["stamp"])
    act(b, action="revoke", stamp=board(b)[0]["stamp"])
    act(a, 409, action="preview", stamp=item["stamp"])
    assert not board(a)[0]["ready"]
    batch = {
        "family": base["family"],
        "recipient": child,
        "confirm": False,
        "entries": [{"digest": base["digest"], "stamp": item["stamp"]}],
    }
    assert client.post(url + "/review", headers=bearer(a), json=batch).status_code == 409
    act(b, action="allow", stamp=board(b)[0]["stamp"])
    assert board(a)[0]["ready"]
    assert client.post(url + "/review", headers=bearer(a), json=batch).status_code == 409
    act(a, 409, action="register", recipient=peer, kind="家书", occurred="2025-04-01")
    other, _, _ = bootstrap(client, engine, 7380)
    assert not board(other)
    act(other, 409, action="preview", stamp=item["stamp"])
    home = client.get("/v1/rosters", headers=bearer(other)).json()["items"][0]
    base = {
        "family": home["familyId"],
        "recipient": next(p["ref"] for p in home["people"] if p["child"]),
        "digest": "a" * 64,
    }
    act(other, action="register", kind="家书", occurred="2025-04-01")
    assert not board(other)[0]["ready"]
    assert len(board(a)) == 1


def test_binding_requires_fresh_consent_and_no_recipient_copy(client, engine):
    from sqlalchemy import text

    from .support import bearer
    from .test_care_grants import bootstrap
    from .test_child_roles import actor_id
    from .test_invitations import register

    a, _, _ = bootstrap(client, engine, 7375)
    kid = register(client, 7378)
    url = "/v1/gifts"

    def board(user):
        return client.get(url, headers=bearer(user)).json()

    home = board(a)["homes"][0]
    target = next(m["ref"] for m in home["people"] if m["name"] == "豆豆")
    base = {"family": home["familyId"], "recipient": target, "digest": "b" * 64}

    def act(action, **kwargs):
        result = client.post(url, headers=bearer(a), json=base | {"action": action} | kwargs)
        assert result.status_code == 200
        return result.json()

    item = act("register", kind="成长里程碑", occurred="2025-04-01")
    base["creator"] = item["creator"]
    old = act("allow", stamp=item["stamp"])
    assert old["ready"] and not old["bound"]
    with engine.begin() as c:
        params = {"kid": actor_id(c, kid), "target": target}
        c.execute(text("update people set account_id=null where account_id=:kid"), params)
        c.execute(
            text(
                "update people set account_id=:kid where person_id=(select person_id from memberships where member_ref=:target)"
            ),
            params,
        )
    now = board(a)["items"][0]
    assert now["bound"] and not now["ready"]
    assert not board(kid)["items"]
    batch = {
        "family": base["family"],
        "recipient": target,
        "confirm": True,
        "entries": [{"digest": base["digest"], "stamp": old["stamp"]}],
    }
    assert client.post(url + "/review", headers=bearer(a), json=batch).status_code == 409
    fresh = act("allow", stamp=now["stamp"])
    batch["entries"][0]["stamp"] = fresh["stamp"]
    assert client.post(url + "/review", headers=bearer(a), json=batch).status_code == 200
    assert not board(kid)["items"]


def test_health_subject_guardians_and_photo_union(client, engine):
    from sqlalchemy import text

    from .support import bearer
    from .test_care_grants import bootstrap
    from .test_child_roles import actor_id, verify
    from .test_invitations import register

    a, b, _ = bootstrap(client, engine, 7360)
    kid = register(client, 7363)
    url = "/v1/gifts"
    home = client.get(url, headers=bearer(a)).json()["homes"][0]
    refs = {m["name"]: m["ref"] for m in home["people"]}
    child = refs["豆豆"]
    me = next(m["ref"] for m in home["people"] if m["mine"])
    peer = refs[b["profile"]["nickname"]]
    base = {"family": home["familyId"], "recipient": child, "creator": me, "digest": "c" * 64}

    def act(user, action, status=200, **args):
        r = client.post(url, headers=bearer(user), json=base | {"action": action} | args)
        assert r.status_code == status, r.text
        return r.json()

    details = {"kind": "身高体重变化", "occurred": "2025-02-01"}
    act(a, "register", 409, **details)
    personal = act(a, "register", **details, subject=me, digest="d" * 64)
    assert act(a, "healthAllow", digest="d" * 64, stamp=personal["stamp"])["ready"]
    with engine.begin() as c:
        pid = c.scalar(
            text("select person_id from memberships where member_ref=:ref"), {"ref": child}
        )
        for u in (a, b):
            aid = actor_id(c, u)
            if not c.scalar(
                text("select 1 from guardian_verifications where child_id=:p and account_id=:a"),
                {"p": pid, "a": aid},
            ):
                verify(c, pid, aid)
        args = {"id": actor_id(c, kid), "pid": pid}
        c.execute(text("update people set account_id=null where account_id=:id"), args)
        c.execute(text("update people set account_id=:id where person_id=:pid"), args)
        for ref in (peer, me):
            c.execute(
                text("insert into mask_subjects(owner,digest,subject) values (:a,:d,:s)"),
                {"a": actor_id(c, a), "d": "f" * 64, "s": f"member:{home['familyId']}:{ref}"},
            )
    from hashlib import sha256

    measurement = "110/20 → 115/22"
    base["digest"] = sha256(measurement.encode()).hexdigest()
    item = act(a, "register", **details, subject=child)
    act(a, "allow", 409, stamp=item["stamp"])
    for u in (a, b, kid):
        assert not item["ready"]
        item = act(u, "healthAllow", stamp=item["stamp"])
    assert item["ready"]
    invitation = {"family": home["familyId"], "recipient": child}

    def request(user, action, status, **data):
        response = client.post(
            url + "/invite", headers=bearer(user), json=invitation | {"action": action} | data
        )
        assert response.status_code == status
        return response.json()

    send = {
        "entries": [{"stamp": item["stamp"], "digest": base["digest"], "value": measurement}],
        "event": "成年",
    }
    ref = request(a, "send", 200, **send)["ref"]
    request(b, "view", 409, ref=ref)
    request(a, "later", 409, ref=ref)
    preview = request(kid, "view", 200, ref=ref)
    assert preview["pages"][0]["value"] == measurement
    take = {"ref": ref, "proof": preview["proof"], "selected": base["digest"]}
    request(b, "accept", 409, **take)
    assert not act(b, "revoke", stamp=item["stamp"])["ready"]
    request(kid, "view", 409, ref=ref)
    request(kid, "accept", 409, **take)
    request(a, "send", 409, **send)
    # Adult recipient is one guardian. Both guardians and the named child
    # independently decide whether this exact health copy may be exported.
    base["recipient"] = invitation["recipient"] = peer
    item = act(a, "register", **details, subject=child)
    for signer in (a, b, kid):
        item = act(signer, "healthAllow", stamp=item["stamp"])
    send["entries"][0]["stamp"] = item["stamp"]
    health = request(a, "send", 200, **send)["ref"]
    view = request(b, "view", 200, ref=health)
    request(b, "accept", 200, ref=health, proof=view["proof"], selected=base["digest"])
    for signer in (b, kid, a):
        assert not request(b, "export", 200, ref=health)["pages"]
        item = act(signer, "allowExport", stamp=item["stamp"])
    assert len(item["signers"]) == 3
    for signer in (a, b, kid):
        assert request(b, "export", 200, ref=health)["pages"] == view["pages"]
        item = act(signer, "revokeExport", stamp=item["stamp"])
        assert not request(b, "export", 200, ref=health)["pages"]
        assert request(b, "archive", 200, ref=health)["pages"] == view["pages"]
        item = act(signer, "allowExport", stamp=item["stamp"])
    base["recipient"] = child
    photo = {"kind": "影像", "digest": "f" * 64, "occurred": "2025-01-01"}
    act(a, "register", 409, **photo)
    item = act(a, "register", **photo, people=[{"ref": peer}])
    assert not act(a, "allow", digest="f" * 64, stamp=item["stamp"])["ready"]


def test_invitation_response(client, engine):
    from concurrent.futures import ThreadPoolExecutor
    from hashlib import sha256
    from uuid import uuid4

    from .support import bearer
    from .test_care_grants import bootstrap

    a, b, c = bootstrap(client, engine, 7391)
    url = "/v1/gifts"

    def board(user):
        return client.get(url, headers=bearer(user)).json()

    home = board(a)["homes"][0]
    target = next(m["ref"] for m in home["people"] if m["name"] == b["profile"]["nickname"])
    scope = {"family": home["familyId"], "recipient": target}
    entries = []
    from sqlalchemy import text

    def identity():
        with engine.connect() as conn:
            return conn.execute(
                text(
                    "select m.member_ref, p.person_id, p.account_id from memberships m join people p using(person_id) where m.family_id=:family order by m.member_ref"
                ),
                {"family": home["familyId"]},
            ).all()

    original = identity()
    for value in ["信", "另一封信", "旧信"]:
        key = sha256(value.encode()).hexdigest()
        args = scope | {"digest": key}
        row = client.post(
            url,
            headers=bearer(a),
            json=args | {"action": "register", "occurred": "2025-04-01", "kind": "家书"},
        ).json()
        item = client.post(
            url,
            headers=bearer(a),
            json=args | {"action": "allow", "stamp": row["stamp"], "creator": row["creator"]},
        ).json()
        entries.append({"digest": key, "stamp": item["stamp"], "value": value})

    def call(user, action, status=200, **args):
        result = client.post(
            url + "/invite", headers=bearer(user), json=scope | {"action": action} | args
        )
        assert result.status_code == status, result.text
        return result.json()

    def send(group):
        return call(a, "send", entries=group, event="毕业", requestId=str(uuid4()))["ref"]

    with ThreadPoolExecutor(2) as pool:
        first, second = pool.map(send, [entries[:2], entries[1::-1]])
    assert first == second

    def museum(user, action, **fields):
        result = client.post(
            "/v1/museum",
            headers=bearer(user),
            json=dict(family=home["familyId"], action=action, **fields),
        )
        assert result.status_code == 200
        return result.json()

    sources = museum(a, "manage")["sources"]
    assert len(sources) == 2
    assert not museum(b, "manage")["sources"]
    link = str(uuid4())
    linked = museum(a, "link", ref=link, source=sources[0]["ref"])
    peer = next(p for p in linked["peers"] if b["profile"]["yangyangId"] in p["name"])
    fields = {"ref": link, "peer": peer["ref"], "expected": peer["name"]}
    museum(a, "share", version=1, **fields)
    assert not museum(b, "list")["items"]
    museum(a, "display", version=2, **fields)
    assert museum(b, "detail", ref=link, version=3)["story"] in ("信", "另一封信")
    museum(a, "hide", version=3, **fields)
    assert not museum(b, "list")["items"]
    assert not board(c)["invitations"]
    call(c, "view", 409, ref=first)
    call(b, "view", 409, ref=first, family=str(uuid4()))
    call(b, "withdraw", 409, ref=first)
    call(a, "send", 409, entries=[entries[0] | {"value": "替换正文"}], event="毕业")
    call(a, "decline", 409, ref=first)
    before = board(a)
    assert len(call(b, "view", ref=first)["pages"]) == 2
    call(b, "later", ref=first)
    assert before == board(a)
    assert board(b)["invitations"][0]["later"]
    call(b, "view", ref=first)
    call(b, "decline", ref=first)
    assert not museum(a, "manage")["items"]
    assert send(entries[1::-1]) == first
    assert not board(b)["invitations"]
    call(b, "view", 409, ref=first)
    last = send(entries[2:])
    call(b, "later", ref=last)
    call(a, "withdraw", ref=last)
    call(b, "view", 409, ref=last)
    assert board(a)["homes"] == [home]
    assert identity() == original
    assert send(entries[2:]) == last
    assert board(a) == before
    assert not board(b)["invitations"]
    ref = send(entries[1:])
    prior = board(a)
    preview = call(b, "view", ref=ref)
    assert board(a) == prior
    take = {"ref": ref, "proof": preview["proof"], "selected": entries[2]["digest"]}
    call(a, "accept", 409, **take)
    call(b, "accept", 409, **(take | {"proof": ""}))
    call(b, "accept", **take)
    call(b, "accept", **take)
    call(b, "accept", 409, **(take | {"selected": entries[1]["digest"]}))
    call(b, "view", 409, ref=ref)
    call(a, "withdraw", 409, ref=ref)
    assert next(n for n in board(a)["invitations"] if n["ref"] == ref)["delivered"]
    call(a, "archive", 409, ref=ref)
    fresh = send(entries)
    call(b, "view", ref=fresh)
    revoke = scope | {
        "creator": row["creator"],
        "action": "revoke",
        "digest": key,
        "stamp": item["stamp"],
    }
    assert client.post(url, headers=bearer(a), json=revoke).status_code == 200
    assert not board(b)["invitations"]
    call(b, "check", 409, ref=fresh)
    call(b, "view", 409, ref=fresh)
    call(a, "send", 409, entries=entries, event="毕业")
    copies = call(b, "archive", ref=ref)["pages"]
    assert copies == [p for p in preview["pages"] if p["value"] == "旧信"]
    assert copies[0]["author"] == a["profile"]["nickname"]
    assert len(board(b)["archives"]) == 1
    # Accepting and retaining the copy is distinct from exporting it.
    call(a, "export", 409, ref=ref)
    assert not call(b, "export", ref=ref)["pages"]

    def export_vote(action):
        current = next(i for i in board(a)["items"] if i["digest"] == key)
        args = revoke | {"action": action, "stamp": current["stamp"]}
        denied = client.post(url, headers=bearer(b), json=args)
        assert denied.status_code == 409
        assert client.post(url, headers=bearer(a), json=args).status_code == 200

    export_vote("allowExport")
    assert call(b, "export", ref=ref)["pages"] == copies
    with ThreadPoolExecutor(2) as pool:
        read = pool.submit(call, b, "export", ref=ref)
        cancel = pool.submit(export_vote, "revokeExport")
        assert read.result()["pages"] in ([], copies)
        cancel.result()
    assert not call(b, "export", ref=ref)["pages"]
    assert call(b, "archive", ref=ref)["pages"] == copies
    race = send(entries[:1])
    with ThreadPoolExecutor(2) as pool:
        withdraw = pool.submit(call, a, "withdraw", ref=race)
        later = pool.submit(
            client.post,
            url + "/invite",
            headers=bearer(b),
            json=scope | {"ref": race, "action": "later"},
        )
        assert later.result().status_code in (200, 409)
        assert withdraw.result()["ref"] == race
    call(b, "view", 409, ref=race)
    assert not board(b)["invitations"]
    assert identity() == original
    export_vote("allowExport")
    assert call(b, "export", ref=ref)["pages"] == copies
    from .test_child_roles import actor_id

    with engine.begin() as conn:
        aid = actor_id(conn, b)
        conn.execute(
            text("update device_sessions set trusted=false where account_id=:aid"), {"aid": aid}
        )
    call(b, "export", 409, ref=ref)
    with engine.begin() as conn:
        conn.execute(
            text("update device_sessions set trusted=true where account_id=:aid"), {"aid": aid}
        )
    # Retire the old family membership reference without changing the permanent person.
    with engine.begin() as conn:
        assert (
            conn.execute(
                text("update memberships set member_ref=gen_random_uuid() where member_ref=:m"),
                {"m": target},
            ).rowcount
            == 1
        )
    assert board(b)["archives"][0]["ref"] == ref
    assert not call(b, "export", ref=ref)["pages"]
    assert call(b, "archive", ref=ref)["pages"] == copies
    call(b, "accept", **take)
    call(b, "view", 409, ref=ref)


def test_gift_family_lock_precedes_person_locks(client, engine):
    from sqlalchemy import event

    from .support import bearer
    from .test_care_grants import bootstrap

    a, _, _ = bootstrap(client, engine, 8846)
    home = client.get("/v1/gifts", headers=bearer(a)).json()["homes"][0]
    target = next(m["ref"] for m in home["people"] if not m["mine"])
    locks = []

    def capture(conn, cursor, statement, parameters, context, many):
        sql = " ".join(statement.lower().split())
        if "for update" in sql or "for share" in sql:
            for table in ("families", "people"):
                if f"from {table} " in sql:
                    locks.append(table)

    event.listen(engine, "before_cursor_execute", capture)
    try:
        result = client.post(
            "/v1/gifts/invite",
            headers=bearer(a),
            json={
                "family": home["familyId"],
                "recipient": target,
                "action": "view",
                "ref": "0" * 64,
            },
        )
        assert result.status_code == 409
        assert locks[:2] == ["families", "people"]
    finally:
        event.remove(engine, "before_cursor_execute", capture)


def exercise_letters(client, child, parent, other, target):
    from base64 import b64encode
    from concurrent.futures import ThreadPoolExecutor
    from hashlib import sha256
    from uuid import uuid4

    from .support import bearer

    def board(u):
        return client.get("/v1/gifts", headers=bearer(u)).json()["invitations"]

    def call(u, action, status=200, **kw):
        r = client.post(
            "/v1/gifts/invite",
            headers=bearer(u),
            json=dict(
                family=target["family"], recipient=target["parentMember"], action=action, **kw
            ),
        )
        assert r.status_code == status, r.text
        return r.json()

    letter = {
        "requestId": uuid4().hex,
        "readers": [target],
        "due": "2025-02-02",
        "kind": "文字",
        "content": "写给家人",
    }
    call(child, "letter", 409, **(letter | {"due": "2999-01-01"}))
    call(child, "letter", 409, **(letter | {"readers": [target | {"roster": 0}]}))
    call(other, "letter", 409, **letter)
    ref = call(child, "letter", **letter)["ref"]
    assert call(child, "letter", **letter)["ref"] == ref
    original = board(child)
    call(other, "view", 409, ref=ref)
    call(parent, "view", ref=ref)
    assert board(child) == original
    call(child, "withdraw", ref=ref)
    call(child, "letter", 409, **letter)
    call(parent, "view", 409, ref=ref)
    second = call(child, "letter", **(letter | {"requestId": uuid4().hex, "due": "2025-03-03"}))[
        "ref"
    ]
    assert second != ref
    call(parent, "decline", ref=second)
    call(parent, "view", 409, ref=second)
    assert not any(n["delivered"] for n in board(child))
    for kind in ("文字", "语音", "视频"):
        raw = kind.encode()
        content = kind if kind == "文字" else b64encode(raw).decode()
        ref = call(
            child,
            "letter",
            **(letter | {"requestId": uuid4().hex, "kind": kind, "content": content}),
        )["ref"]
        before = board(child)
        preview = call(parent, "view", ref=ref)
        assert board(child) == before
        args = {"ref": ref, "proof": preview["proof"], "selected": sha256(raw).hexdigest()}
        call(parent, "accept", **args)
        assert call(parent, "archive", ref=ref)["pages"][0]["value"] == content
        assert next(n for n in board(child) if n["ref"] == ref)["delivered"]
    ref = call(child, "letter", **(letter | {"requestId": uuid4().hex}))["ref"]
    preview = call(parent, "view", ref=ref)

    def compete(pair):
        u, action = pair
        return client.post(
            "/v1/gifts/invite",
            headers=bearer(u),
            json={
                "family": target["family"],
                "recipient": target["parentMember"],
                "action": action,
                "ref": ref,
                "proof": preview["proof"],
                "selected": preview["pages"][0]["digest"],
            },
        ).status_code

    with ThreadPoolExecutor(2) as pool:
        assert sorted(pool.map(compete, [(child, "withdraw"), (parent, "accept")])) == [200, 409]
    call(parent, "view", 409, ref=ref)
