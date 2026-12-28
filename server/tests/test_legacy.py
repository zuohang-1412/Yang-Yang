from .support import bearer
from .test_care_grants import bootstrap


def test_intent(client, engine):
    a, b, _ = bootstrap(client, engine, 9887)
    home = client.get("/v1/rosters", headers=bearer(a)).json()["items"][0]
    family = home["familyId"]
    peer = next(p["ref"] for p in home["people"] if p["name"] == b["profile"]["nickname"])
    name = next(
        p["name"]
        for p in client.post(
            "/v1/oral-history", headers=bearer(a), json={"family": family, "action": "list"}
        ).json()["peers"]
        if p["ref"] == peer
    )

    def call(action="list", user=a, status=200, **args):
        r = client.post(
            "/v1/legacy",
            headers=bearer(user),
            json=dict(family=family, recipient=peer, expected=name, action=action, **args),
        )
        assert r.status_code == status, r.status_code
        return r.json()

    assert not call()["entries"]
    page = {"source": "diary", "digest": "f" * 64, "condition": "review"}
    call("save", entries=[page], status=409)
    call("policy", policy="selected")
    call("save", revision=1, entries=[page | {"source": "session"}], status=422)
    call("save", revision=1, entries=[page | {"source": "gift"}], status=409)
    assert call("save", revision=1, entries=[page])["entries"]
    call("save", revision=1, entries=[page], status=409)
    call(user=b, status=409)
    assert not call("policy", revision=2, policy="delete")["entries"]
    assert call()["policy"] == "delete"
    call("save", revision=3, entries=[page], status=409)


def test_cross_home_diary_and_health(client, engine):
    from sqlalchemy import select
    from sqlalchemy.orm import Session

    from yangyang.family.models import Family, Membership
    from yangyang.identity.models import Person

    from .test_child_roles import actor_id
    from .test_new_home import register

    a, b, c = [register(client, n) for n in (9881, 9882, 9883)]
    homes = []
    with Session(engine) as db:
        people = [
            db.scalar(select(Person).filter_by(account_id=actor_id(db, x))) for x in (a, b, c)
        ]
        for other in people[1:]:
            f = Family()
            db.add(f)
            db.flush()
            pair = [
                Membership(family_id=f.family_id, person_id=p.person_id) for p in (people[0], other)
            ]
            db.add_all(pair)
            db.flush()
            homes.append({"family": str(f.family_id), "recipient": str(pair[1].member_ref)})
        db.commit()

    def post(path, data, status=200, user=a):
        r = client.post("/v1/" + path, headers=bearer(user), json=data)
        assert r.status_code == status, r.status_code
        return r.json()

    def act(i, action="list", revision=0, status=200, **kw):
        h = homes[i]
        name = post("oral-history", {"action": "list", "family": h["family"]})["peers"][0]["name"]
        return post(
            "legacy", dict(**h, expected=name, action=action, revision=revision, **kw), status
        )

    page = {"source": "diary", "digest": "e" * 64, "condition": "review"}
    for policy in ("delete", "private"):
        rev = act(0)["revision"]
        act(0, "policy", rev, policy="selected")
        for i in range(2):
            act(i, "save", rev + i + 1, entries=[page])
        act(0, "policy", rev + 3, policy=policy)
        act(1, "save", rev + 3, 409, entries=[page])
        assert all(not act(i)["entries"] for i in range(2))
    base = dict(**homes[0], digest="a" * 64)
    subject = post("oral-history", {"action": "list", "family": base["family"]}, user=b)["peers"][
        0
    ]["ref"]
    item = post(
        "gifts",
        dict(
            **base, action="register", occurred="2025-01-01", kind="身高体重变化", subject=subject
        ),
    )

    def vote(action, item):
        return post("gifts", dict(**base, action=action, creator=subject, stamp=item["stamp"]))

    item = vote("healthAllow", item)
    rev = act(0)["revision"]
    entry = {
        "source": "gift",
        "digest": base["digest"],
        "stamp": item["stamp"],
        "condition": "review",
    }
    act(0, "save", rev, 409, entries=[entry])
    entry["health"] = True
    act(0, "save", rev, 409, entries=[dict(**entry, memoir=True)])
    act(0, "save", rev, entries=[entry])
    vote("revoke", item)
    assert act(0)["paused"] and not act(0)["entries"]
    act(0, "withdraw", rev + 1)
    act(0, "save", rev, 409, entries=[entry])
    act(0, "policy", rev + 2, policy="selected")
    act(0, "save", rev + 3, 409, entries=[page | {"digest": base["digest"]}])
    # A different author's grant must not invalidate this owner's diary.
    post(
        "gifts",
        {
            "family": homes[0]["family"],
            "recipient": subject,
            "action": "register",
            "kind": "家书",
            "digest": page["digest"],
            "occurred": "2025-01-01",
        },
        user=b,
    )
    act(0, "save", rev + 3, entries=[page])
    from yangyang.identity.models import Account

    with Session(engine) as db:
        db.get(Account, actor_id(db, b)).active = False
        db.commit()

    def manage(op, version, **kw):
        return post("legacy", {**homes[0], "expected": "", "action": op, "revision": version, **kw})

    assert manage("overview", 0)["revision"] == rev + 4
    manage("policy", rev + 4, policy="private")
    manage("clear", rev + 5)
    with Session(engine) as db:
        db.get(Account, actor_id(db, b)).active = True
        db.commit()
    assert not act(0)["entries"]
    act(0, "save", rev + 4, 409, entries=[page])

    act(0, "policy", rev + 6, policy="selected")
    act(0, "save", rev + 7, entries=[page])
    old_name = post("oral-history", {"family": homes[0]["family"], "action": "list"})["peers"][0][
        "name"
    ]
    replacement = register(client, 9906)
    with Session(engine) as db:
        incoming = actor_id(db, replacement)
        db.scalar(select(Person).filter_by(account_id=incoming)).account_id = None
        db.flush()
        db.scalar(select(Person).filter_by(account_id=actor_id(db, b))).account_id = incoming
        db.commit()
    post(
        "legacy",
        dict(**homes[0], expected=old_name, action="save", revision=rev + 8, entries=[page]),
        409,
    )
    assert act(0)["paused"] and not act(0)["entries"]
    act(0, "withdraw", rev + 8)
