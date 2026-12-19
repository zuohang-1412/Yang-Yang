from concurrent.futures import ThreadPoolExecutor

from sqlalchemy import text

from .support import bearer
from .test_child_roles import actor_id, roles, verify
from .test_families import families
from .test_invitations import register
from .test_parent_invitations import (
    DECIDE,
    INVITE,
    child,
    decide,
    invitation,
    joint,
    payload,
    post,
    setup,
)

REVIEWS = "/v1/guardian-reviews"


def inbox(client, user):
    response = client.get(REVIEWS, headers=bearer(user))
    assert response.status_code == 200 and response.headers["cache-control"] == "no-store"
    return response.json()["items"]


def test_guardian_outside_roster_and_no_substitution(client, engine):
    owner, other, data = setup(client, engine, 941)
    decide(client, other, invitation(client, other), "father")
    guardian = register(client, 943)
    stranger = register(client, 944)
    with engine.begin() as c:
        kid = c.scalar(
            text("SELECT child_id FROM child_registration_consents WHERE request_id=:r"),
            {"r": data["requestId"]},
        )
        verify(c, kid, actor_id(c, guardian))
    ref = post(client, owner, INVITE, payload(client, owner, other, "joint_basic"))["invitationId"]
    assert not families(client, guardian)
    assert client.get(REVIEWS).status_code == 401
    assert not inbox(client, stranger)
    (item,) = inbox(client, guardian)
    assert item["invitationId"] == ref and item["childName"] == "豆豆"
    assert (
        item["senderName"] == owner["profile"]["nickname"]
        and item["recipientName"] == other["profile"]["nickname"]
    )
    assert item["canReview"] and not item["recipientAgreed"]
    assert item["reviewers"] == [
        {"nickname": guardian["profile"]["nickname"], "isMe": True, "approved": False}
    ]
    assert "familyId" not in item and "childId" not in item and "yangyangId" not in str(item)
    assert not inbox(client, owner)[0]["canReview"]
    assert not inbox(client, other)[0]["canReview"]
    assert not inbox(client, other)[0]["reviewers"]
    decide(client, owner, ref, "approve", 404)
    post(
        client,
        guardian,
        DECIDE,
        {"invitationId": ref, "decision": "approve", "actor": other["profile"]["yangyangId"]},
        422,
    )
    assert decide(client, other, ref, "accept_joint")["status"] == "pending"
    assert inbox(client, guardian)[0]["recipientAgreed"]
    assert len(roles(client, owner)[0]["managers"]) == 1
    assert decide(client, guardian, ref, "approve")["status"] == "accepted"
    assert len(roles(client, owner)[0]["managers"]) == 2
    assert not families(client, guardian)
    assert not inbox(client, guardian)


def test_qualification_changed_requires_fresh_votes(client, engine):
    a, b, ref, kid = joint(client, engine, 945)
    decide(client, b, ref, "accept_joint")
    decide(client, a, ref, "approve")
    first = inbox(client, b)[0]
    assert first["canReview"] and sum(r["approved"] for r in first["reviewers"]) == 1
    assert not inbox(client, a)[0]["canReview"]
    with engine.begin() as c:
        c.execute(
            text(
                "UPDATE guardian_verifications SET version=version+1 WHERE child_id=:k AND account_id=:a"
            ),
            {"k": kid, "a": actor_id(c, a)},
        )
    changed = inbox(client, b)[0]
    assert changed["needsRecheck"] and not changed["canReview"]
    assert not child(client, b)["parentInvitations"][0]["canReview"]
    decide(client, b, ref, "approve", 409)
    assert not inbox(client, a)
    assert len(roles(client, a)[0]["managers"]) == 1
    new = post(client, a, INVITE, payload(client, a, b, "joint_basic"))["invitationId"]
    assert new != ref
    fresh = inbox(client, a)[0]
    assert not fresh["recipientAgreed"] and not any(r["approved"] for r in fresh["reviewers"])
    decide(client, b, new, "accept_joint")
    with ThreadPoolExecutor(max_workers=2) as pool:
        replies = list(pool.map(lambda user: decide(client, user, new, "approve"), [a, b]))
    assert sorted(r["status"] for r in replies) == ["accepted", "pending"]
    assert len(roles(client, a)[0]["managers"]) == 2


def test_no_silent_approvals_or_private_roster_after_revocation(client, engine):
    a, b, ref, kid = joint(client, engine, 947)
    decide(client, b, ref, "accept_joint")
    decide(client, b, ref, "approve")
    with engine.begin() as c:
        c.execute(
            text(
                "UPDATE guardian_verifications SET state='revoked' WHERE child_id=:k AND account_id=:a"
            ),
            {"k": kid, "a": actor_id(c, a)},
        )
    row = inbox(client, b)[0]
    assert row["needsRecheck"] and not row["reviewers"] and not row["canReview"]
    decide(client, a, ref, "approve", 409)
    assert len(roles(client, a)[0]["managers"]) == 1


def test_new_guardian_needs_fresh_invitation_and_expired_request_is_hidden(client, engine):
    a, b, ref, kid = joint(client, engine, 949, two=False)
    newcomer = register(client, 951)
    decide(client, a, ref, "approve")
    with engine.begin() as c:
        verify(c, kid, actor_id(c, newcomer))
    assert not inbox(client, newcomer)
    assert inbox(client, a)[0]["needsRecheck"]
    decide(client, b, ref, "accept_joint", 409)
    ref = post(client, a, INVITE, payload(client, a, b, "joint_basic"))["invitationId"]
    assert inbox(client, newcomer)[0]["canReview"]
    with engine.begin() as c:
        c.execute(
            text(
                "UPDATE guardian_verifications SET state='suspended' WHERE child_id=:k AND account_id=:a"
            ),
            {"k": kid, "a": actor_id(c, newcomer)},
        )
    assert not inbox(client, newcomer)
    assert inbox(client, a)[0]["needsRecheck"]
    with engine.begin() as c:
        c.execute(
            text("UPDATE parent_invitations SET expires_at=now() WHERE invitation_id=:id"),
            {"id": ref},
        )
    assert not inbox(client, a) and not inbox(client, b)
    decide(client, a, ref, "approve", 409)
    assert len(roles(client, a)[0]["managers"]) == 1


def test_solo_notice_cannot_offer_approval_with_old_guardian_snapshot(client, engine):
    from .test_solo import SOLO, invite, permit
    from .test_solo import inbox as solo_inbox

    owner, guest = [register(client, n) for n in (952, 953)]
    body = permit(engine, owner)
    post(client, owner, SOLO, body)
    ref = invite(client, owner, guest)["invitationId"]
    decide(client, guest, ref, "mother")
    with engine.begin() as c:
        kid = c.scalar(
            text("SELECT child_id FROM child_registration_consents WHERE consent_id=:id"),
            {"id": body["consentId"]},
        )
        for user in (owner, guest):
            verify(c, kid, actor_id(c, user))
    post(client, owner, INVITE, payload(client, owner, guest, "joint_basic"))
    assert solo_inbox(client, guest)[0]["notice"]["canReview"]
    with engine.begin() as c:
        c.execute(
            text(
                "UPDATE guardian_verifications SET version=version+1 WHERE child_id=:kid AND account_id=:id"
            ),
            {"kid": kid, "id": actor_id(c, owner)},
        )
    assert not solo_inbox(client, guest)[0]["notice"]["canReview"]
    assert not child(client, owner)["parentInvitations"][0]["canReview"]
