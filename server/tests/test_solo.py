from concurrent.futures import ThreadPoolExecutor
from uuid import uuid4

from sqlalchemy import text

from .support import bearer
from .test_child_registration import CREATE, context, form
from .test_child_roles import actor_id, roles
from .test_families import families
from .test_family_relations import graph, node
from .test_invitations import register
from .test_parent_invitations import INVITE, decide, home, post, public

CHECK = "/v1/solo-child-checks"
SOLO = "/v1/solo-children"
INBOX = "/v1/solo-parent-inbox"
LOOKUP = "/v1/solo-parent-candidates"


def permit(engine, user):
    consent = str(uuid4())
    with engine.begin() as c:
        c.execute(
            text("""INSERT INTO solo_starts(consent_id,account_id,expires_at)
            VALUES(:id,:actor,now()+interval '30 minutes')"""),
            {"id": consent, "actor": actor_id(c, user)},
        )
    return {
        "consentId": consent,
        "nickname": "小满",
        "parentRole": "father",
        "requestId": str(uuid4()),
    }


def inbox(client, user):
    result = client.get(INBOX, headers=bearer(user))
    assert result.status_code == 200
    return result.json()["items"]


def candidate(house, recipient, index=0):
    return context(house) | {
        "recipientId": public(recipient),
        "childRef": house["children"][index]["childRef"],
    }


def invite(client, owner, other, index=0, status=200):
    body = candidate(home(client, owner), other, index) | {
        "kind": "parent",
        "requestId": str(uuid4()),
    }
    return post(client, owner, INVITE, body, status)


def test_single_parent_starts_atomically_no_empty_home_or_duplicate(client, engine):
    owner = register(client, 801)
    stranger = register(client, 802)
    assert client.get(CHECK).status_code == 401
    assert client.get(CHECK, headers=bearer(owner)).status_code == 409
    body = permit(engine, owner)
    assert client.get(CHECK, headers=bearer(owner)).json()["consentId"] == body["consentId"]
    post(client, stranger, SOLO, body, 409)
    post(client, owner, SOLO, body | {"nickname": " "}, 422)
    post(client, owner, SOLO, body | {"familyId": str(uuid4())}, 422)
    assert not families(client, owner)
    with ThreadPoolExecutor(max_workers=3) as pool:
        results = list(pool.map(lambda _: post(client, owner, SOLO, body), range(3)))
    assert results[0] == results[1] == results[2]
    post(client, owner, SOLO, body | {"nickname": "变更"}, 409)
    post(client, owner, SOLO, permit(engine, owner), 409)
    (house,) = families(client, owner)
    assert house["members"] == [{"profile": owner["profile"], "relation": "me"}]
    (child,) = house["children"]
    assert child["nickname"] == "小满" and child["parentRole"] == "father"
    assert child["canInviteParent"] and child["canInviteElder"]
    assert len(roles(client, owner)[0]["managers"]) == 1
    tree = graph(client, owner, house)
    assert (
        len(tree["members"]) == 2
        and len(tree["links"]) == 1
        and tree["links"][0]["kind"] == "father"
    )
    assert node(tree, "小满")["memberRef"] == child["childRef"]
    graph(client, stranger, house, 404)
    with engine.connect() as conn:
        assert (
            conn.scalar(
                text("SELECT count(*) FROM memberships WHERE family_id=:id"),
                {"id": house["familyId"]},
            )
            == 2
        )
        assert (
            conn.scalar(
                text("SELECT count(*) FROM partnerships WHERE family_id=:id"),
                {"id": house["familyId"]},
            )
            == 0
        )


def test_other_parent_accepts_with_no_automatic_partnership_or_management(client, engine):
    owner, mom, outsider = [register(client, n) for n in (803, 804, 805)]
    body = permit(engine, owner)
    post(client, owner, SOLO, body)
    before = home(client, owner)
    lookup = candidate(before, mom)
    assert post(client, owner, LOOKUP, lookup) == mom["profile"]
    post(client, outsider, LOOKUP, lookup, 404)
    post(client, owner, LOOKUP, candidate(before, owner), 404)
    first = invite(client, owner, mom)
    assert first["status"] == "pending"
    assert not families(client, mom)
    assert not inbox(client, outsider)
    (item,) = inbox(client, mom)
    assert item["childName"] == "小满" and item["sender"] == owner["profile"]
    assert "childRef" not in item and "familyId" not in item
    ref = first["invitationId"]
    assert ref == item["notice"]["invitationId"]
    invite(client, owner, outsider, status=409)
    decide(client, outsider, ref, "mother", 404)
    decide(client, owner, ref, "mother", 404)
    with ThreadPoolExecutor(max_workers=2) as pool:
        replies = list(pool.map(lambda _: decide(client, mom, ref, "mother"), range(2)))
    assert replies[0] == replies[1] and replies[0]["status"] == "accepted"
    assert post(client, owner, SOLO, body)["requestId"] == body["requestId"]
    (after,) = families(client, owner)
    assert after["familyId"] == before["familyId"]
    assert after["children"][0]["childRef"] == before["children"][0]["childRef"]
    assert after["children"][0]["otherParents"] == [
        {"nickname": mom["profile"]["nickname"], "role": "mother"}
    ]
    assert {m["relation"] for m in after["members"]} == {"me", "parent"}
    assert not roles(client, mom) and not families(client, mom)
    assert not client.get("/v1/managed-children", headers=bearer(mom)).json()["items"]
    assert inbox(client, mom)[0]["status"] == "accepted"
    assert inbox(client, mom)[0]["confirmedRole"] == "mother"
    graph(client, mom, after, 404)
    tree = graph(client, owner, after)
    assert {edge["kind"] for edge in tree["links"]} == {"mother", "father"}
    invite(client, owner, outsider, status=404)
    with engine.connect() as c:
        assert (
            c.scalar(
                text("SELECT count(*) FROM memberships WHERE family_id=:id"),
                {"id": before["familyId"]},
            )
            == 3
        )
        assert not c.scalar(
            text("SELECT count(*) FROM partnerships WHERE family_id=:id"), {"id": after["familyId"]}
        )


def test_cancel_decline_reinvite_and_link_second_child_without_duplicate_adult(client, engine):
    owner, guest = [register(client, n) for n in (806, 807)]
    post(client, owner, SOLO, permit(engine, owner))
    initial = home(client, owner)
    for actor, action in [(owner, "withdraw"), (guest, "decline")]:
        ref = invite(client, owner, guest)["invitationId"]
        decide(client, actor, ref, action)
        assert not inbox(client, guest) and not families(client, guest)
        assert home(client, owner)["members"] == initial["members"]
    ref = invite(client, owner, guest)["invitationId"]
    decide(client, guest, ref, "mother")
    first = home(client, owner)
    post(
        client,
        owner,
        CREATE,
        form(client, engine, owner, first) | {"nickname": "小寒", "parentRole": "father"},
    )
    assert [i["childName"] for i in inbox(client, guest)] == ["小满"]
    newer = home(client, owner)
    index = next(i for i, c in enumerate(newer["children"]) if c["nickname"] == "小寒")
    other = invite(client, owner, guest, index)
    decide(client, guest, other["invitationId"], "mother")
    assert len(home(client, owner)["members"]) == 2
    assert {i["childName"] for i in inbox(client, guest)} == {"小满", "小寒"}
    assert len(graph(client, owner, first)["members"]) == 4


def test_stale_consent_and_duplicate_solo_creation_do_not_add_families(client, engine):
    owner = register(client, 808)
    stale = permit(engine, owner)
    with engine.begin() as c:
        c.execute(
            text("UPDATE solo_starts SET expires_at=now() WHERE consent_id=:id"),
            {"id": stale["consentId"]},
        )
    post(client, owner, SOLO, stale, 409)
    assert not families(client, owner)
    a, b = permit(engine, owner), permit(engine, owner)
    with ThreadPoolExecutor(max_workers=2) as pool:
        responses = list(
            pool.map(lambda data: client.post(SOLO, json=data, headers=bearer(owner)), [a, b])
        )
    assert sorted(r.status_code for r in responses) == [200, 409]
    assert len(families(client, owner)) == 1
    assert len(home(client, owner)["children"]) == 1


def test_parent_and_elder_invitations_cannot_grant_both_roles(client, engine):
    from .test_elder_invitations import draft, respond, send_elder

    owner, guest = [register(client, n) for n in (809, 810)]
    post(client, owner, SOLO, permit(engine, owner))
    elder = send_elder(client, owner, draft(client, owner, guest))
    ref = invite(client, owner, guest)["invitationId"]
    respond(client, guest, elder)
    assert not inbox(client, guest)
    assert home(client, owner)["children"][0]["canInviteParent"]
    decide(client, guest, ref, "mother", 404)
    invite(client, owner, guest, status=404)
    assert {m["relation"] for m in home(client, owner)["members"]} == {"me", "elder"}


def test_parent_acceptance_invalidates_pending_elder_invitation(client, engine):
    from .test_elder_invitations import draft, respond, send_elder
    from .test_elder_invitations import inbox as elder_inbox

    owner, guest = [register(client, n) for n in (816, 817)]
    post(client, owner, SOLO, permit(engine, owner))
    elder = send_elder(client, owner, draft(client, owner, guest))
    ref = invite(client, owner, guest)["invitationId"]
    decide(client, guest, ref, "mother")
    assert not any(i["status"] == "pending" for i in elder_inbox(client, guest))
    respond(client, guest, elder, status=409)
    assert {m["relation"] for m in home(client, owner)["members"]} == {"me", "parent"}


def test_solo_managed_home_checks_and_separate_joint_review(client, engine):
    from .test_child_roles import verify
    from .test_parent_invitations import COMBINED, payload

    owner, guest = [register(client, n) for n in (811, 812)]
    body = permit(engine, owner)
    post(client, owner, SOLO, body)
    current = home(client, owner)
    post(
        client,
        owner,
        COMBINED,
        form(client, engine, owner, current) | {"recipientId": public(guest)},
        404,
    )
    ref = invite(client, owner, guest)["invitationId"]
    assert home(client, owner)["children"][0]["parentContacts"] == [guest["profile"]]
    decide(client, guest, ref, "mother")
    assert home(client, owner)["children"][0]["parentContacts"] == [guest["profile"]]
    with engine.begin() as c:
        kid = c.scalar(
            text("SELECT child_id FROM child_registration_consents WHERE consent_id=:id"),
            {"id": body["consentId"]},
        )
        for user in (owner, guest):
            verify(c, kid, actor_id(c, user))
    joint = post(client, owner, INVITE, payload(client, owner, guest, "joint_basic"))
    entry = inbox(client, guest)[0]["notice"]
    assert entry["kind"] == "joint_basic" and entry["canReview"]
    ref = joint["invitationId"]
    for actor, action in [(guest, "accept_joint"), (owner, "approve")]:
        assert decide(client, actor, ref, action)["status"] == "pending"
        assert len(roles(client, guest)[0]["managers"]) == 1
    assert decide(client, guest, ref, "approve")["status"] == "accepted"
    assert len(roles(client, guest)[0]["managers"]) == 2
    assert len(inbox(client, guest)) == 1
    assert not families(client, guest)


def test_no_second_home_if_partner_already_joined_or_solo_grant_revoked(client, engine):
    from .test_child_registration import pair

    existing, _, _ = pair(client, 813)
    post(client, existing, SOLO, permit(engine, existing), 409)
    assert len(families(client, existing)) == 1
    account = register(client, 815)
    body = permit(engine, account)
    with engine.begin() as c:
        c.execute(
            text("UPDATE solo_starts SET revoked_at=now() WHERE consent_id=:id"),
            {"id": body["consentId"]},
        )
    post(client, account, SOLO, body, 409)
    assert not families(client, account)


def test_late_write_failure_rolls_back_home_and_leaves_grant_reusable(client, engine):
    import pytest
    from sqlalchemy import event

    from yangyang.children.models import ChildOrigin

    owner = register(client, 818)
    body = permit(engine, owner)

    def fail_after_insert(mapper, connection, target):
        raise RuntimeError("模拟建档最后一步中断")

    event.listen(ChildOrigin, "after_insert", fail_after_insert)
    try:
        with pytest.raises(RuntimeError, match="模拟建档最后一步中断"):
            post(client, owner, SOLO, body)
    finally:
        event.remove(ChildOrigin, "after_insert", fail_after_insert)
    with engine.connect() as c:
        assert (
            c.scalar(
                text("select family_id from solo_starts where consent_id=:id"),
                {"id": body["consentId"]},
            )
            is None
        )
        assert not c.scalar(
            text(
                "select count(*) from memberships m join people p using(person_id) where p.account_id=:id"
            ),
            {"id": actor_id(c, owner)},
        )
    assert not families(client, owner)
    post(client, owner, SOLO, body)
    assert len(families(client, owner)) == 1 and len(home(client, owner)["children"]) == 1


def test_managed_choices(client, engine):
    owner, other = register(client, 851), register(client, 852)
    path = "/v1/managed-children"

    def choices(user):
        return client.get(path, headers=bearer(user)).json()["items"]

    assert client.get(path).status_code == 401
    assert not choices(owner)
    post(client, owner, SOLO, permit(engine, owner))
    (first,) = choices(owner)
    body = form(client, engine, owner, home(client, owner), "father")
    post(client, owner, CREATE, body | {"nickname": "小满"})
    with engine.begin() as conn:
        conn.execute(
            text("""UPDATE child_origins SET birth_date='2024-01-01'
                 WHERE created_by=:id"""),
            {"id": actor_id(conn, owner)},
        )
    a, b = choices(owner)
    assert a["childName"] == b["childName"] == "小满"
    assert (a["childNumber"], b["childNumber"]) == (1, 2)
    assert first["storyRef"] == a["storyRef"] != b["storyRef"]
    assert first["childRef"] == a["childRef"] != b["childRef"]
    assert first["rosterVersion"] != a["rosterVersion"]
    with engine.begin() as conn:
        conn.execute(
            text("""UPDATE child_managers SET authorization_ref=gen_random_uuid()
                    WHERE authorization_ref=:ref"""),
            {"ref": a["authorizationRef"]},
        )
    renewed, same = choices(owner)
    assert renewed["storyRef"] == a["storyRef"]
    assert renewed["authorizationRef"] != a["authorizationRef"]
    assert same == b
    a = renewed
    assert not choices(other)
    with engine.begin() as conn:
        conn.execute(
            text("DELETE FROM child_managers WHERE authorization_ref=:ref"),
            {"ref": a["authorizationRef"]},
        )
    assert choices(owner) == [b]
    with engine.begin() as conn:
        conn.execute(
            text("""UPDATE child_origins SET birth_date=current_date + 1
                    WHERE child_id=(SELECT child_id FROM child_managers
                                    WHERE authorization_ref=:ref)"""),
            {"ref": b["authorizationRef"]},
        )
    assert not choices(owner)
