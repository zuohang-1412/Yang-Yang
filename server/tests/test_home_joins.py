from concurrent.futures import ThreadPoolExecutor
from uuid import uuid4

import pytest
from sqlalchemy import text

from .support import bearer
from .test_child_registration import context
from .test_child_roles import actor_id, verify
from .test_invitations import register
from .test_parent_invitations import home, post, public
from .test_solo import SOLO, permit

URL = "/v1/home-joins"


def listing(client, user):
    return client.get(URL, headers=bearer(user)).json()


def setup_join(client, engine, n, managed=True):
    admin, manager, guardian = [register(client, n + i) for i in range(3)]
    for user in [admin, manager]:
        post(client, user, SOLO, permit(engine, user))
    with engine.begin() as c:
        kid = c.scalar(
            text("select child_id from child_managers where account_id=:a"),
            {"a": actor_id(c, manager)},
        )
        verify(c, kid, actor_id(c, guardian))
        verify(c, kid, actor_id(c, manager))
        if not managed:
            c.execute(
                text("update people set account_id=null where account_id=:a"),
                {"a": actor_id(c, guardian)},
            )
            c.execute(
                text("update people set account_id=:a where person_id=:k"),
                {"a": actor_id(c, guardian), "k": kid},
            )
    body = context(home(client, admin)) | {
        "managed": managed,
        "publicId": public(manager if managed else guardian),
    }
    post(client, admin, URL, body)
    ref = listing(client, admin)["items"][0]["ref"]
    return admin, manager, guardian, kid, ref


def act(client, user, ref, action, authorization="", status=200):
    return post(
        client,
        user,
        URL + "/decision",
        {"ref": ref, "action": action, "authorization": authorization},
        status,
    ).get("status")


def test_unanimous(client, engine):
    a, m, g, k, r = setup_join(client, engine, 8100)
    assert not listing(client, g)["items"]
    act(client, m, r, "select", str(k), 409)
    act(client, m, r, "select", listing(client, a)["choices"][0]["authorization"], 409)
    assert (
        act(client, m, r, "select", listing(client, m)["choices"][0]["authorization"]) == "review"
    )
    act(client, a, r, "approve", status=409)
    assert len(home(client, a)["children"]) == 1
    with ThreadPoolExecutor(2) as pool:
        assert sorted(pool.map(lambda u: act(client, u, r, "approve"), [g, m])) == [
            "joined",
            "review",
        ]
    act(client, g, r, "approve", status=409)
    assert len(home(client, a)["children"]) == 2
    assert len(home(client, m)["children"]) == 1
    with engine.connect() as c:
        for table, count in [("memberships", 2), ("child_managers", 1), ("parent_links", 1)]:
            key = "person_id" if table == "memberships" else "child_id"
            assert c.scalar(text(f"select count(*) from {table} where {key}=:k"), {"k": k}) == count


@pytest.mark.parametrize("mode", ["oppose", "version", "suspended", "ended", "missing", "expired"])
def test_stop(client, engine, mode):
    a, m, g, k, r = setup_join(
        client,
        engine,
        8200 + 10 * ["oppose", "version", "suspended", "ended", "missing", "expired"].index(mode),
    )
    auth = listing(client, m)["choices"][0]["authorization"]
    if mode == "missing":
        with engine.begin() as c:
            c.execute(text("delete from guardian_verifications where child_id=:k"), {"k": k})
        assert act(client, m, r, "select", auth) == "stale"
        return
    assert act(client, m, r, "select", auth) == "review"
    assert act(client, m, r, "approve") == "review"
    act(client, m, r, "approve", status=409)
    if mode == "oppose":
        assert act(client, g, r, "oppose") == "stopped"
    else:
        stmt = {
            "version": "update guardian_verifications set version=2 where child_id=:k",
            "suspended": "update guardian_verifications set state='suspended' where child_id=:k",
            "ended": "update child_managers set ends_at=now() where child_id=:k",
            "expired": "update child_home_joins set expires=now() where child_id=:k",
        }[mode]
        with engine.begin() as c:
            c.execute(text(stmt), {"k": k})
        assert act(client, g, r, "approve") == "stale"
    assert len(home(client, a)["children"]) == 1
    assert len(home(client, m)["children"]) == 1


def test_self(client, engine):
    a, m, g, _k, r = setup_join(client, engine, 8300, False)
    act(client, m, r, "accept", status=409)
    assert not listing(client, m)["choices"]
    assert act(client, g, r, "accept") == "joined"
    assert len(home(client, a)["children"]) == 2
    assert not client.get("/v1/growth", headers=bearer(g)).json()["items"]
    assert not client.get("/v1/timeline", headers=bearer(g)).json()["items"]


def test_account_conflict_preserves_original(client, engine):
    a, m, g, k, r = setup_join(client, engine, 8400, False)
    with engine.begin() as c:
        identity = actor_id(c, g)
        c.execute(text("update people set account_id=null where person_id=:k"), {"k": k})
        c.execute(
            text("update people set account_id=:a where nickname='家人8402'"), {"a": identity}
        )
    item = listing(client, g)["items"][0]
    assert item["status"] == "stale" and "小满" not in item["title"]
    assert act(client, g, r, "accept") == "stale"
    assert len(home(client, m)["children"]) == len(home(client, a)["children"]) == 1


def test_invitation_replay_and_cancel(client, engine):
    a, m, g, k, r = setup_join(client, engine, 8410)
    body = context(home(client, a)) | {"managed": True, "publicId": public(m)}
    post(client, a, URL, body, 409)
    post(client, g, URL, body, 404)
    post(client, a, URL, body | {"childId": str(k)}, 422)
    act(client, g, r, "cancel", status=409)
    assert act(client, m, r, "cancel") == "stopped"
    act(client, m, r, "select", listing(client, m)["choices"][0]["authorization"], 409)
    post(client, a, URL, body)
    assert listing(client, m)["items"][0]["ref"] != r


def test_qualification_change_on_refresh(client, engine):
    a, m, g, k, r = setup_join(client, engine, 8420)
    act(client, m, r, "select", listing(client, m)["choices"][0]["authorization"])
    with engine.begin() as c:
        c.execute(
            text(
                "update guardian_verifications set version=version+1 where child_id=:k and account_id=:a"
            ),
            {"k": k, "a": actor_id(c, g)},
        )
    assert not listing(client, g)["items"]
    assert listing(client, m)["items"][0]["status"] == "stale"
    assert act(client, m, r, "approve") == "stale"
    assert len(home(client, a)["children"]) == 1


def test_shared_authority(client, engine):
    a, m, g, k, r = setup_join(client, engine, 8500)
    act(client, m, r, "select", listing(client, m)["choices"][0]["authorization"])
    for u in [g, m]:
        act(client, u, r, "approve")
    url = "/v1/growth"

    def items(u):
        return client.get(url, headers=bearer(u)).json()["items"]

    assert len(items(a)) == 1  # 本家的另一位孩子
    with engine.begin() as c:
        c.execute(
            text("insert into child_managers(child_id,account_id,role) values (:k,:a,'joint')"),
            {"k": k, "a": actor_id(c, a)},
        )

    def body(u):
        return {"ticket": next(x["ticket"] for x in items(u) if x["shared"]), "activity": "walk"}

    first, second = body(m), body(a)
    for user in [m, a]:
        assert next(x for x in items(user) if x["shared"])["viewers"] == "我"
    post(client, a, url, first, 409)
    post(client, m, url, first)

    def growth(user):
        rows = client.get("/v1/timeline", headers=bearer(user)).json()["items"]
        return [row for row in rows if row["kind"] == "成长"]

    (entry,) = growth(m)
    assert entry["title"] == "散步"
    assert entry["member"] and entry["family"] == items(m)[0]["home"]
    assert not growth(a)
    assert next(x for x in items(a) if x["shared"])["entries"] == []
    post(client, a, url, second | {"activity": "read"})
    assert items(m)[0]["entries"][0]["activity"] == "walk"
    with engine.begin() as c:
        c.execute(
            text("update child_managers set ends_at=now() where child_id=:k and role='primary'"),
            {"k": k},
        )
        c.execute(
            text("update child_managers set role='primary' where child_id=:k and role='joint'"),
            {"k": k},
        )
    for u, b in [(m, first), (a, second)]:
        post(client, u, url, b, 409)
    assert not items(m)
    assert not growth(m)
    assert next(x for x in items(a) if x["shared"])["entries"][0]["activity"] == "read"


def test_partner_has_no_growth_access(client, engine):
    from .test_child_registration import pair

    parent, partner, target = pair(client, 8510)
    manager = register(client, 8512)
    post(client, manager, SOLO, permit(engine, manager))
    with engine.begin() as c:
        account = actor_id(c, manager)
        kid = c.scalar(
            text("select child_id from child_managers where account_id=:a"), {"a": account}
        )
        verify(c, kid, account)
    post(client, parent, URL, context(target) | {"managed": True, "publicId": public(manager)})
    ref = listing(client, parent)["items"][0]["ref"]
    act(client, manager, ref, "select", listing(client, manager)["choices"][0]["authorization"])
    assert act(client, manager, ref, "approve") == "joined"
    assert home(client, partner)["children"]
    assert client.get("/v1/growth", headers=bearer(partner)).json() == {"items": []}
    ticket = client.get("/v1/growth", headers=bearer(manager)).json()["items"][0]["ticket"]
    post(client, partner, "/v1/growth", {"ticket": ticket, "activity": "walk"}, 409)


def test_account_without_previous_home(client, engine):
    owner, kid, stranger = [register(client, n) for n in (8800, 8801, 8802)]
    post(client, owner, SOLO, permit(engine, owner))
    original = home(client, owner)
    body = context(original) | {"managed": False, "publicId": public(kid)}
    post(client, owner, URL, body)
    item = listing(client, kid)["items"][0]
    assert item["status"] == "invited"
    ref = item["ref"]
    for other in (owner, stranger):
        act(client, other, ref, "accept", status=409)
    assert home(client, owner) == original
    assert act(client, kid, ref, "accept") == "joined"
    act(client, kid, ref, "accept", status=409)
    updated = home(client, owner)
    assert updated["children"][:-1] == original["children"]
    assert updated["children"][-1]["parentRole"] == "account_member"
    post(client, owner, URL, body | context(updated), 409)
    with engine.connect() as c:
        assert c.execute(
            text("""
            select m.manages_roster, cm.account_id from people p
            join memberships m on m.person_id=p.person_id
            left join child_managers cm on cm.child_id=p.person_id
            where p.account_id=:a
        """),
            {"a": actor_id(c, kid)},
        ).all() == [(False, None)]


def test_two_parents_invite_same_account(client, engine):
    from .test_families import ACCEPT, send

    a, b, kid = [register(client, n) for n in (8810, 8811, 8812)]
    post(client, b, ACCEPT, send(client, a, b))
    body = context(home(client, a)) | {"managed": False, "publicId": public(kid)}
    post(client, a, URL, body)
    post(client, b, URL, body, 409)
    ref = listing(client, kid)["items"][0]["ref"]
    assert act(client, kid, ref, "accept") == "joined"
    for parent in (a, b):
        result = home(client, parent)
        assert len(result["members"]) == 2
        assert len(result["children"]) == 1
        assert result["children"][0]["nickname"] == "家人8812"
        assert result["children"][0]["parentRole"] == "account_member"


def shared_managers(client, engine, seed=8590):
    from fastapi.testclient import TestClient

    receiver = TestClient(client.app)
    a, m, g, k, r = setup_join(client, engine, seed)
    act(client, m, r, "select", listing(client, m)["choices"][0]["authorization"])
    for u in [g, m]:
        act(client, u, r, "approve")
    with engine.begin() as c:
        c.execute(
            text("insert into child_managers(child_id,account_id,role) values (:k,:a,'joint')"),
            {"k": k, "a": actor_id(c, a)},
        )

        c.execute(
            text("""insert into memberships(family_id,person_id,manages_roster)
            select :f, person_id,false from people where account_id=:a"""),
            {"f": home(client, a)["familyId"], "a": actor_id(c, g)},
        )
        c.execute(
            text("insert into child_managers(child_id,account_id,role) values (:k,:a,'joint')"),
            {"k": k, "a": actor_id(c, g)},
        )

    def records(device, user):
        return next(
            x for x in device.get("/v1/growth", headers=bearer(user)).json()["items"] if x["shared"]
        )

    return receiver, a, m, g, k, r, records


def test_share_one_child_record(client, engine):
    receiver, a, m, g, k, _r, records = shared_managers(client, engine)
    for kind, n in [("height", 1020), ("height", 1050), ("weight", 160), ("vaccine", 1)]:
        post(
            client,
            m,
            "/v1/growth",
            {
                "amount": n,
                "vaccine": int(kind == "vaccine"),
                "activity": kind,
                "ticket": records(client, m)["ticket"],
            },
        )
    post(
        client,
        m,
        "/v1/growth",
        {"activity": "vaccine", "amount": 1, "vaccine": 2, "ticket": records(client, m)["ticket"]},
    )

    def target(e, user):
        return next(
            t for t in e["targets"] if t["viewer"].startswith(user["profile"]["nickname"] + "（")
        )

    url = "/v1/growth/share"
    post(
        client,
        m,
        "/v1/growth/measurements",
        {
            "ticket": records(client, m)["ticket"],
            "requestId": str(uuid4()),
            "measured": "2025-02-01T07:15+08:00",
            "cm": "102.0",
            "kg": "",
            "confirmed": True,
        },
    )
    for fact in [
        "体重 16 kg",
        "疫苗 A 第 1 剂",
        "疫苗 B 第 1 剂",
        "2025-02-01T07:15+08:00 · 手录 · 身高 102.0 cm · 体重 未记录",
    ]:

        def toggle(user, action, expected=fact):
            row = next(e for e in records(client, m)["entries"] if e["fact"] == expected)
            post(client, m, url, {"ticket": target(row, user)["ticket"], "action": action})

        def timeline_titles():
            return [
                r["title"]
                for r in client.get("/v1/timeline", headers=bearer(a)).json()["items"]
                if r["kind"] == "成长"
            ]

        toggle(a, "share")
        assert records(receiver, a)["entries"][0]["recorder"] == ""
        assert timeline_titles() == [fact]
        assert not records(receiver, g)["entries"]
        toggle(g, "share")
        assert [e["fact"] for e in records(receiver, a)["entries"]] == [fact]
        toggle(a, "stop")
        assert not timeline_titles()
        assert not records(receiver, a)["entries"]
        assert [e["fact"] for e in records(receiver, g)["entries"]] == [fact]
        toggle(g, "stop")
        assert not records(receiver, g)["entries"]
    card = records(client, m)
    assert not records(receiver, a)["entries"]
    selected = next(e for e in card["entries"] if e["fact"] == "身高 102 cm")
    body = {"ticket": target(selected, a)["ticket"], "action": "share"}
    url = "/v1/growth/share"
    post(receiver, a, url, body, 409)
    for _ in range(2):
        post(client, m, url, body)
    post(client, m, "/v1/growth", {"amount": 1100, "activity": "height", "ticket": card["ticket"]})
    received = records(receiver, a)["entries"]
    assert [e["activity"] for e in received] == ["height"]
    assert received[0]["fact"] == selected["fact"]
    assert received[0]["createdAt"] == selected["createdAt"]
    assert not received[0]["targets"]

    def choice():
        return target(
            next(
                e for e in records(client, m)["entries"] if e["createdAt"] == selected["createdAt"]
            ),
            a,
        )["ticket"]

    stop = {"ticket": choice(), "action": "stop"}
    post(client, m, url, stop)
    post(client, m, url, body, 409)
    assert not records(receiver, a)["entries"]
    body["ticket"] = choice()
    post(client, m, url, body)
    post(client, m, url, stop, 409)
    with engine.begin() as c:
        c.execute(
            text("update child_managers set ends_at=now() where child_id=:k and role='primary'"),
            {"k": k},
        )
    post(client, m, url, body, 409)
    assert not records(receiver, a)["entries"]


def test_two_households_independent_care(client, engine):
    from datetime import UTC, datetime, timedelta
    from uuid import uuid4

    from fastapi.testclient import TestClient

    from .test_care_grants import GRANTS, OPTIONS, VIEW, answer, items
    from .test_elder_invitations import respond, send_elder
    from .test_families import families
    from .test_stop_care import stop

    a, m, g, k, r = setup_join(client, engine, 9370)
    act(client, m, r, "select", listing(client, m)["choices"][0]["authorization"])
    for u in [g, m]:
        act(client, u, r, "approve")
    other = home(client, a)["familyId"]
    # 同一主要代管人在另一家也有独立成员资格和亲子关系。
    with engine.begin() as c:
        params = {"f": other, "k": k, "a": actor_id(c, m)}
        c.execute(
            text("""insert into memberships(family_id,person_id,manages_roster)
            select :f, person_id,false from people where account_id=:a"""),
            params,
        )
        c.execute(
            text("""insert into parent_links(family_id,child_id,parent_id,role)
            select :f,:k,person_id,'father' from people where account_id=:a"""),
            params,
        )

    path = "/v1/managed-children"
    left, right = items(client, m, path)
    assert left["familyId"] != right["familyId"]
    assert left["authorizationRef"] == right["authorizationRef"]
    assert left["storyRef"] != right["storyRef"]

    from .test_feeding import READ, WRITE, feed, target
    from .test_sleep import sleep

    bowel = sleep(target(left)) | {"note": "左家备注"}
    post(client, m, "/v1/bowel-record", bowel)
    assert not post(client, m, "/v1/bowel-history", {"target": target(right)})["items"]
    post(client, m, "/v1/bowel-record", bowel | {"target": target(right)}, 409)
    assert (
        post(client, m, "/v1/bowel-history", {"target": target(left)})["items"][0]["note"]
        == "左家备注"
    )

    def start(child):
        return client.post("/v1/sleep-start", headers=bearer(m), json=sleep(target(child)))

    with ThreadPoolExecutor(2) as pool:
        starts = list(pool.map(start, [left, right]))
    assert sorted(r.status_code for r in starts) == [200, 409]
    for child, response in zip([left, right], starts, strict=True):
        state = post(client, m, "/v1/sleep-current", {"target": target(child)})
        assert bool(state["items"]) == (response.status_code == 200)
        if response.status_code == 409:
            sleep_id = next(r.json()["items"][0]["sleepId"] for r in starts if r.status_code == 200)
            post(client, m, "/v1/sleep-end", sleep(target(child)) | {"sleepId": sleep_id}, 409)
            assert not state["history"]

    for unit in ("毫升", "分钟"):
        body = feed(target(left), unit)

        def submit(child, body=body):
            return client.post(WRITE, headers=bearer(m), json=body | {"target": target(child)})

        with ThreadPoolExecutor(2) as pool:
            results = list(pool.map(submit, [left, right]))
        assert sorted(r.status_code for r in results) == [200, 409]
        for child, response in zip([left, right], results, strict=True):
            rows = post(client, m, READ, {"target": target(child)})["items"]
            assert sum(row["unit"] == unit for row in rows) == int(response.status_code == 200)

    grants = []
    for i, owner in enumerate([m, a]):
        device = TestClient(client.app)
        elder = register(device, 9374 + i)
        family = next(f for f in families(client, owner) if (f["familyId"] == other) == (i == 1))
        with engine.begin() as c:
            ref = c.scalar(
                text("select member_ref from memberships where family_id=:f and person_id=:k"),
                {"f": family["familyId"], "k": k},
            )
        invite = send_elder(
            client,
            owner,
            context(family)
            | {
                "childRef": str(ref),
                "role": ["maternal_grandmother", "paternal_grandmother"][i],
                "yangyangId": public(elder),
            },
        )
        respond(device, elder, invite)
        option = next(o for o in items(client, m, OPTIONS) if o["childRef"] == str(ref))
        now = datetime.now(UTC)
        grant = post(
            client,
            m,
            GRANTS,
            context(option)
            | {
                "childRef": str(ref),
                "recipientRef": option["recipients"][0]["memberRef"],
                "category": "sleep",
                "access": "view",
                "requestId": str(uuid4()),
                "startsAt": (now - timedelta(seconds=5)).isoformat(),
                "endsAt": (now + timedelta(hours=1)).isoformat(),
            },
        )
        scope = {"grantId": grant["grantId"], "category": "sleep"}
        post(device, elder, VIEW, scope, 409)
        answer(device, elder, grant)
        post(device, elder, VIEW, scope)
        assert not items(device, elder, path)
        assert not items(device, elder, "/v1/growth")
        grants.append((device, elder, grant, scope))
    stop(client, m, grants[0][2])
    for i, (device, elder, _, scope) in enumerate(grants):
        post(device, elder, VIEW, scope, 200 if i else 409)


def test_vaccine_visibility(client, engine):
    receiver, a, m, g, _, _, records = shared_managers(client, engine, 8594)

    def enter(user, dose):
        return post(
            client,
            user,
            "/v1/growth/vaccinations",
            {
                "project": "星苗",
                "dose": dose,
                "given": "2025-01-01",
                "clinic": "来源门诊" if user == m else "本家门诊",
                "requestId": str(uuid4()),
                "ticket": records(client, user)["ticket"],
            },
        )["previous"]

    for dose in (1, 2):
        assert not enter(m, dose)
    assert not enter(a, 1)

    def toggle(action):
        entry = records(client, m)["entries"][0]
        option = next(
            t for t in entry["targets"] if t["viewer"].startswith(a["profile"]["nickname"] + "（")
        )
        post(client, m, "/v1/growth/share", {"action": action, "ticket": option["ticket"]})

    toggle("share")
    facts = records(client, m)["entries"]
    post(
        client,
        m,
        "/v1/growth/tooth",
        {
            "ticket": records(client, m)["ticket"],
            "requestId": str(uuid4()),
            "revision": 0,
            "source": "",
            "position": "UR5",
            "day": "2025-03-01",
        },
    )
    assert records(client, m)["teeth"] == [{"position": "UR5", "day": "2025-03-01"}]
    post(
        client,
        m,
        "/v1/growth/tooth",
        {
            "ticket": records(client, m)["ticket"],
            "requestId": str(uuid4()),
            "revision": 1,
            "source": "UR5",
            "position": "UR5",
            "day": "2025-04-01",
            "event": "loss",
        },
    )
    assert not records(receiver, a)["teeth"]
    assert not records(receiver, a)["toothHistory"]
    for rev, day in enumerate(["2030-01-01", "2030-01-04", ""]):
        post(
            client,
            m,
            "/v1/growth/clinic",
            {
                "ticket": records(client, m)["ticket"],
                "requestId": str(uuid4()),
                "revision": rev,
                "day": day,
            },
        )
        assert records(client, m)["entries"] == facts
        assert records(client, m)["clinicDay"] == day
        shared = records(receiver, a)
        assert not shared["clinicDay"] and shared["clinicRevision"] == 0
        assert "2030-01" not in str(shared["entries"])
    assert enter(a, 2) == "星苗 第 2 剂 · 2025-01-01 · 来源门诊"
    assert "来源门诊" not in str(records(receiver, g))
    toggle("stop")
    assert not enter(a, 2)
    assert "来源门诊" not in str(records(receiver, a))
    with ThreadPoolExecutor(2) as pool:
        assert sorted(pool.map(lambda u: enter(u, 3), [a, g])) == [
            "",
            "星苗 第 3 剂 · 2025-01-01 · 本家门诊",
        ]
