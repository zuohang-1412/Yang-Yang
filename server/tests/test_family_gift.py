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
    item = act(a, "register", **details, subject=child)
    act(a, "allow", 409, stamp=item["stamp"])
    for u in (a, b, kid):
        assert not item["ready"]
        item = act(u, "healthAllow", stamp=item["stamp"])
    assert item["ready"]
    assert not act(b, "revoke", stamp=item["stamp"])["ready"]
    photo = {"kind": "影像", "digest": "f" * 64, "occurred": "2025-01-01"}
    act(a, "register", 409, **photo)
    item = act(a, "register", **photo, people=[{"ref": peer}])
    assert not act(a, "allow", digest="f" * 64, stamp=item["stamp"])["ready"]
