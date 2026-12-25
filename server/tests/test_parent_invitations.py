from concurrent.futures import ThreadPoolExecutor
from uuid import uuid4

import pytest
from sqlalchemy import text

from .support import bearer
from .test_child_registration import CREATE, context, form, pair
from .test_child_roles import actor_id, roles, verify
from .test_families import families
from .test_invitations import register

COMBINED = CREATE + "/with-parent"
INVITE = "/v1/parent-invitations"
DECIDE = INVITE + "/decisions"


def post(client, user, url, body, status=200):
    result = client.post(url, json=body, headers=bearer(user))
    assert result.status_code == status, result.text
    return result.json()


def public(user):
    return user["profile"]["yangyangId"]


def home(client, user):
    return families(client, user)[0]


def child(client, user):
    return home(client, user)["children"][0]


def invitation(client, user):
    return child(client, user)["parentInvitations"][0]["invitationId"]


def payload(client, user, target, kind="parent"):
    current = home(client, user)
    return context(current) | {
        "requestId": str(uuid4()),
        "recipientId": public(target),
        "childRef": current["children"][0]["childRef"],
        "kind": kind,
    }


def decide(client, user, ref, decision, status=200):
    return post(client, user, DECIDE, {"invitationId": ref, "decision": decision}, status)


def setup(client, engine, n, *, combined=True):
    a, b, initial = pair(client, n)
    data = form(client, engine, a, initial)
    if combined:
        data["recipientId"] = public(b)
    post(client, a, COMBINED if combined else CREATE, data)
    return a, b, data


def test_registration_with_parent_atomic_private_retry(client, engine):
    a, b, initial = pair(client, 301)
    other = register(client, 303)
    body = form(client, engine, a, initial)
    for bad in (a, other):
        post(client, a, COMBINED, body | {"recipientId": public(bad)}, 404)
        assert home(client, a) == initial
    data = body | {"recipientId": public(b)}
    first = post(client, a, COMBINED, data)
    assert post(client, a, COMBINED, data) == first
    post(client, a, CREATE, body, 409)
    post(client, a, COMBINED, body | {"recipientId": public(other)}, 409)
    ref = invitation(client, a)
    assert ref == invitation(client, b)
    assert child(client, b)["otherParents"] == []
    assert child(client, b)["parentInvitations"][0]["direction"] == "received"
    assert len(child(client, a)["parentInvitations"]) == 1
    assert not roles(client, b)
    assert not families(client, other)
    assert client.post(DECIDE, json={"invitationId": ref, "decision": "father"}).status_code == 401
    for actor in (a, other):
        decide(client, actor, ref, "father", 404)
    decide(client, b, ref, "withdraw", 404)
    decide(client, b, ref, "accept_joint", 409)
    with ThreadPoolExecutor(max_workers=3) as pool:
        results = list(pool.map(lambda _: decide(client, b, ref, "father"), range(3)))
    assert all(r["status"] == "accepted" for r in results)
    decide(client, b, ref, "mother", 409)
    for actor in (a, b):
        current = home(client, actor)
        assert len(current["members"]) == 2 and len(current["children"]) == 1
        assert current["children"][0]["otherParents"] == [
            {"nickname": b["profile"]["nickname"], "role": "father"}
        ]
    assert not roles(client, b)
    assert len(roles(client, a)[0]["managers"]) == 1
    with engine.connect() as conn:
        kid = conn.scalar(
            text("SELECT child_id FROM child_registration_consents WHERE request_id=:r"),
            {"r": data["requestId"]},
        )
        assert str(kid) not in str(home(client, a))
        assert (
            conn.scalar(
                text("SELECT count(*) FROM memberships WHERE family_id=:f"),
                {"f": initial["familyId"]},
            )
            == 3
        )


def test_existing_parent_invitation_authority_and_reissue(client, engine):
    a, b, data = setup(client, engine, 304, combined=False)
    other = register(client, 306)
    assert child(client, a)["canInviteParent"] and not child(client, b)["canInviteParent"]
    req = payload(client, a, b)
    post(client, b, INVITE, payload(client, b, a), 404)
    post(client, other, INVITE, req, 404)
    for change in (
        {"recipientId": public(other)},
        {"childRef": str(uuid4())},
        {"recipientId": public(a)},
    ):
        post(client, a, INVITE, req | change, 404)
    post(client, a, INVITE, req | {"kind": "joint_basic"}, 409)
    post(client, a, INVITE, req | {"rosterVersion": 1}, 409)
    first = post(client, a, INVITE, req)
    assert post(client, a, INVITE, req) == first
    post(client, a, INVITE, payload(client, a, b), 409)
    post(client, a, COMBINED, data | {"recipientId": public(b)}, 409)
    assert decide(client, b, first["invitationId"], "decline")["status"] == "declined"
    decide(client, b, first["invitationId"], "mother", 409)
    ref = post(client, a, INVITE, payload(client, a, b))["invitationId"]
    assert decide(client, a, ref, "withdraw")["status"] == "withdrawn"
    ref = post(client, a, INVITE, payload(client, a, b))["invitationId"]
    with engine.begin() as conn:
        conn.execute(
            text("UPDATE parent_invitations SET expires_at=now() WHERE invitation_id=:i"),
            {"i": ref},
        )
    decide(client, b, ref, "father", 409)
    assert child(client, a)["canInviteParent"]
    assert not roles(client, b)
    ref = post(client, a, INVITE, payload(client, a, b))["invitationId"]
    with engine.begin() as conn:
        conn.execute(
            text("UPDATE child_managers SET ends_at=now() WHERE account_id=:a"),
            {"a": actor_id(conn, a)},
        )
    decide(client, b, ref, "father", 409)
    assert not child(client, a)["canInviteParent"]
    assert not child(client, b)["otherParents"]


def joint(client, engine, n, two=True):
    a, b, data = setup(client, engine, n)
    decide(client, b, invitation(client, b), "father")
    req = payload(client, a, b, "joint_basic")
    assert child(client, a)["jointNeedsVerification"]
    assert not child(client, b)["jointNeedsVerification"]
    post(client, a, INVITE, req, 409)
    with engine.begin() as conn:
        kid = conn.scalar(
            text("SELECT child_id FROM child_registration_consents WHERE request_id=:r"),
            {"r": data["requestId"]},
        )
        verify(conn, kid, actor_id(conn, a))
        if two:
            verify(conn, kid, actor_id(conn, b))
    assert not child(client, a)["jointNeedsVerification"]
    ref = post(client, a, INVITE, req)["invitationId"]
    return a, b, ref, kid


@pytest.mark.parametrize("two,n", [(True, 307), (False, 309)])
def test_joint_requires_separate_recipient_and_one_or_all_guardians(client, engine, two, n):
    a, b, ref, _kid = joint(client, engine, n, two)

    def choices(actor):
        result = client.get("/v1/managed-children", headers=bearer(actor))
        assert result.status_code == 200
        return result.json()["items"]

    (primary,) = choices(a)
    assert not choices(b)  # Parent and even guardian status do not confer management.
    decide(client, b, ref, "father", 409)
    decide(client, a, ref, "accept_joint", 404)
    assert decide(client, b, ref, "accept_joint")["status"] == "pending"
    assert len(roles(client, a)[0]["managers"]) == 1
    if two:
        assert decide(client, b, ref, "approve")["status"] == "pending"
        assert len(roles(client, a)[0]["managers"]) == 1
    else:
        decide(client, b, ref, "approve", 404)
    with ThreadPoolExecutor(max_workers=2) as pool:
        results = list(pool.map(lambda _: decide(client, a, ref, "approve"), range(2)))
    assert all(r["status"] == "accepted" for r in results)
    assert [m["role"] for m in roles(client, b)[0]["managers"]] == ["primary", "joint"]
    (other,) = choices(b)
    assert primary["childRef"] == other["childRef"]
    assert primary["storyRef"] != other["storyRef"]
    assert primary["authorizationRef"] != other["authorizationRef"]
    assert roles(client, b)[0]["canConfirmAsGuardian"] is two
    assert not child(client, a)["canInviteJoint"]
    assert len(home(client, a)["members"]) == 2
    post(client, a, INVITE, payload(client, a, b, "joint_basic"), 409)


@pytest.mark.parametrize(
    "issue,n",
    [
        ("version", 311),
        ("revoked", 313),
        ("new", 315),
        ("suspended", 317),
        ("expired", 319),
        ("oppose", 321),
    ],
)
def test_changed_or_disputed_guardians_never_grant_joint(client, engine, issue, n):
    a, b, ref, kid = joint(client, engine, n)
    decide(client, b, ref, "accept_joint")
    decide(client, b, ref, "approve")
    if issue == "oppose":
        assert decide(client, a, ref, "oppose")["status"] == "declined"
        decide(client, a, ref, "approve", 409)
    else:
        if issue == "new":
            other = register(client, 323)
        with engine.begin() as conn:
            if issue == "new":
                verify(conn, kid, actor_id(conn, other))
            else:
                change = {
                    "version": "version=version+1",
                    "revoked": "state='revoked'",
                    "suspended": "state='suspended'",
                    "expired": "valid_until=now()",
                }[issue]
                conn.execute(
                    text(
                        f"UPDATE guardian_verifications SET {change} WHERE child_id=:kid AND account_id=:b"
                    ),
                    {"kid": kid, "b": actor_id(conn, b)},
                )
        decide(client, a, ref, "approve", 409)
    assert len(roles(client, a)[0]["managers"]) == 1
    assert child(client, b)["otherParents"][0]["role"] == "father"


def test_simulated_eligibility_never_grants_consent(client, engine):
    from uuid import UUID

    from .seed_parent_guardians import seed

    a, b, _ = setup(client, engine, 324)
    ref = invitation(client, a)
    with pytest.raises(ValueError):
        seed(engine, UUID(ref))
    decide(client, b, ref, "father")
    seed(engine, UUID(ref))
    with pytest.raises(ValueError):
        seed(engine, UUID(ref))
    assert len(roles(client, b)[0]["guardians"]) == 2
    assert len(roles(client, b)[0]["managers"]) == 1
    ref = post(client, a, INVITE, payload(client, a, b, "joint_basic"))["invitationId"]
    assert child(client, a)["parentInvitations"][0]["canReview"]
    for guardian in (a, b):
        assert decide(client, guardian, ref, "approve")["status"] == "pending"
        assert not child(client, guardian)["parentInvitations"][0]["canReview"]
    assert len(roles(client, b)[0]["managers"]) == 1
    assert decide(client, b, ref, "decline")["status"] == "declined"
    assert child(client, a)["canInviteJoint"]
    assert len(roles(client, b)[0]["managers"]) == 1


def test_parent_withdraw_and_confirm_have_one_final_result(client, engine):
    a, b, _ = setup(client, engine, 326)
    ref = invitation(client, b)

    def action(user, decision):
        return client.post(
            DECIDE, json={"invitationId": ref, "decision": decision}, headers=bearer(user)
        )

    with ThreadPoolExecutor(max_workers=2) as pool:
        replies = list(pool.map(action, (a, b), ("withdraw", "father")))
    assert sorted(r.status_code for r in replies) == [200, 409]
    confirmed = replies[1].status_code == 200
    for viewer in (a, b):
        assert bool(child(client, viewer)["otherParents"]) is confirmed
        assert not child(client, viewer)["parentInvitations"]
    assert not roles(client, b)


def test_same_name_children_joint_review_is_isolated(client, engine):
    a, b, first = setup(client, engine, 328, combined=False)
    post(client, a, CREATE, form(client, engine, a, home(client, a)))
    initial = home(client, a)
    ref1, ref2 = [k["childRef"] for k in initial["children"]]
    assert ref1 != ref2
    body = payload(client, a, b) | {"childRef": ref2}
    ref = post(client, a, INVITE, body)["invitationId"]
    post(client, a, INVITE, body | {"childRef": ref1}, 409)
    decide(client, b, ref, "father")
    sibling, kid = home(client, a)["children"]
    assert not sibling["otherParents"] and kid["otherParents"]
    assert sibling["canInviteParent"] and kid["canInviteJoint"]
    with engine.begin() as conn:
        original = conn.scalar(
            text("SELECT child_id FROM child_registration_consents WHERE request_id=:r"),
            {"r": first["requestId"]},
        )
        verify(conn, original, actor_id(conn, a))
    post(client, a, INVITE, payload(client, a, b, "joint_basic") | {"childRef": ref2}, 409)
    assert not roles(client, b)


def test_invitation_failure_rolls_back_whole_registration(client, engine):
    from sqlalchemy.exc import IntegrityError

    a, b, initial = pair(client, 330)
    body = form(client, engine, a, initial) | {"recipientId": public(b)}
    with engine.begin() as conn:
        conn.execute(
            text(
                "ALTER TABLE parent_invitations ADD CONSTRAINT reject_invitation CHECK (kind IS NULL) NOT VALID"
            )
        )
    try:
        with pytest.raises(IntegrityError, match="reject_invitation"):
            client.post(COMBINED, json=body, headers=bearer(a))
    finally:
        with engine.begin() as conn:
            conn.execute(text("ALTER TABLE parent_invitations DROP CONSTRAINT reject_invitation"))
    assert home(client, a) == initial
    assert roles(client, a) == []
    assert post(client, a, COMBINED, body)["requestId"] == body["requestId"]
