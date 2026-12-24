"""复核期间暂停申请指向的共同代管。其他身份和授权分别核对。"""

from concurrent.futures import ThreadPoolExecutor
from uuid import uuid4

import pytest
from sqlalchemy import text

from .support import bearer
from .test_child_authorizations import AUTHORIZATIONS, scopes
from .test_child_reviews import ACTIONS, REVIEWS, action, review_list, simulate
from .test_child_roles import actor_id, child, manage, roles, verify
from .test_invitations import register
from .test_parent_invitations import INVITE, decide, home, joint, payload, post

WITHDRAW = REVIEWS + "/withdrawals"


def withdrawal(grant):
    return {"requestId": str(uuid4()), "authorizationRef": grant["authorizationRef"]}


def suspended(client, user):
    return client.get(AUTHORIZATIONS, headers=bearer(user)).json()["suspended"]


def granted(client, engine, n, two=True):
    a, b, ref, kid = joint(client, engine, n, two=two)
    decide(client, b, ref, "accept_joint")
    decide(client, a, ref, "approve")
    if two:
        decide(client, b, ref, "approve")
    return a, b, scopes(client, a)[0], kid


def test_withdrawal_suspends_joint_only_and_rechecks_on_restore(client, engine):
    a, b, grant, kid = granted(client, engine, 1250, two=False)
    outsider = register(client, 1252)
    before = home(client, a)
    assert roles(client, b)[0]["managers"]

    def choices():
        result = client.get("/v1/managed-children", headers=bearer(b))
        assert result.status_code == 200
        return result.json()["items"]

    (original,) = choices()
    req = withdrawal(grant)
    assert client.post(WITHDRAW, json=req).status_code == 401
    post(client, outsider, WITHDRAW, req, 404)
    post(client, b, WITHDRAW, req, 404)
    post(client, a, WITHDRAW, req | {"actor": "other"}, 422)
    with engine.connect() as conn:
        primary = conn.scalar(
            text(
                "SELECT authorization_ref FROM child_managers WHERE child_id=:k AND role='primary'"
            ),
            {"k": kid},
        )
    post(client, a, WITHDRAW, req | {"authorizationRef": str(primary)}, 404)
    case = post(client, a, WITHDRAW, req)
    assert case["reason"] == "withdrawal" and case["status"] == "submitted"
    assert case["sourceTail"] == grant["authorizationRef"][-6:].upper()
    assert not choices()
    assert not roles(client, b)
    assert [m["role"] for m in roles(client, a)[0]["managers"]] == ["primary"]
    assert not scopes(client, a) and suspended(client, a) == [grant]
    assert not suspended(client, b) and not review_list(client, b)["cases"]
    assert home(client, a)["members"] == before["members"]
    assert home(client, a)["children"][0]["otherParents"] == before["children"][0]["otherParents"]
    assert not home(client, a)["children"][0]["canInviteJoint"]
    post(client, a, INVITE, payload(client, a, b, "joint_basic"), 409)
    assert post(client, a, WITHDRAW, req) == case
    post(client, a, WITHDRAW, withdrawal(grant), 409)
    with pytest.raises(ValueError):
        simulate(engine, case, "closed")
    simulate(engine, case, "needs_info")
    case = review_list(client, a)["cases"][0]
    case = post(client, a, ACTIONS, action(case, "supplement"))
    simulate(engine, case, "returned")
    case = review_list(client, a)["cases"][0]
    case = post(client, a, ACTIONS, action(case, "appeal"))
    assert not roles(client, b)
    simulate(engine, case, "restored")
    assert choices()[0]["storyRef"] == original["storyRef"]
    restored = post(client, a, WITHDRAW, req)
    assert restored["status"] == "restored"
    assert [e["status"] for e in restored["history"]] == [
        "submitted",
        "needs_info",
        "supplemented",
        "returned",
        "appealed",
        "restored",
    ]
    new = scopes(client, a)[0]
    assert new["authorizationRef"] != grant["authorizationRef"]
    assert roles(client, b) and not suspended(client, a)
    post(client, a, WITHDRAW, withdrawal(grant), 404)
    assert scopes(client, a) == [new]


def test_concurrent_guardians_only_one_case_manager_keeps_independent_guardian_role(client, engine):
    a, b, grant, _ = granted(client, engine, 1260)
    with ThreadPoolExecutor(max_workers=2) as pool:
        results = list(
            pool.map(
                lambda actor: client.post(WITHDRAW, json=withdrawal(grant), headers=bearer(actor)),
                [a, b],
            )
        )
    assert sorted(r.status_code for r in results) == [200, 409]
    requester, other = (a, b) if results[0].status_code == 200 else (b, a)
    (case,) = review_list(client, requester)["cases"]
    assert not review_list(client, other)["cases"]
    assert suspended(client, other) == [grant]
    assert roles(client, b)[0]["canConfirmAsGuardian"]
    assert [m["role"] for m in roles(client, b)[0]["managers"]] == ["primary"]
    post(client, other, ACTIONS, action(case, "appeal"), 404)
    simulate(engine, case, "revoked")
    assert review_list(client, requester)["cases"][0]["status"] == "revoked"
    assert not suspended(client, a) and not scopes(client, a)
    assert home(client, a)["children"][0]["canInviteJoint"]
    retry = post(client, a, INVITE, payload(client, a, b, "joint_basic"))["invitationId"]
    decide(client, b, retry, "accept_joint")
    decide(client, a, retry, "approve")
    assert not scopes(client, a)
    decide(client, b, retry, "approve")
    (next_grant,) = scopes(client, a)
    assert next_grant["authorizationRef"] != grant["authorizationRef"]
    post(client, a, WITHDRAW, withdrawal(grant), 404)
    assert scopes(client, b) == [next_grant]


def test_subject_can_withdraw_only_own_grant_same_name_sibling_is_unaffected(client, engine):
    kid, adult, helper = [register(client, n) for n in (1270, 1271, 1272)]
    with engine.begin() as c:
        me = c.scalar(
            text("select person_id from people where account_id=:a"), {"a": actor_id(c, kid)}
        )
        sibling = child(c, kid["profile"]["nickname"])
        for subject in [me, sibling]:
            manage(c, subject, actor_id(c, adult))
            manage(c, subject, actor_id(c, helper), "joint")
            verify(c, subject, actor_id(c, adult))
    (mine,) = scopes(client, kid)
    (theirs,) = [g for g in scopes(client, adult) if g != mine]
    post(client, kid, WITHDRAW, withdrawal(theirs), 404)
    req = withdrawal(mine)
    case = post(client, kid, WITHDRAW, req)
    assert scopes(client, adult) == [theirs] and suspended(client, adult) == [mine]
    assert not review_list(client, adult)["cases"]
    assert len(roles(client, helper)) == 1
    post(client, kid, WITHDRAW, req | {"authorizationRef": theirs["authorizationRef"]}, 404)
    simulate(engine, case, "revoked")
    assert len(roles(client, helper)) == 1
    assert not scopes(client, kid)


def test_old_proof_or_ended_grant_cannot_be_restored_by_review(client, engine):
    a, b, grant, kid = granted(client, engine, 1280)
    req = withdrawal(grant)
    case = post(client, a, WITHDRAW, req)
    with engine.begin() as c:
        c.execute(
            text(
                "UPDATE guardian_verifications SET version=version+1 WHERE child_id=:k AND account_id=:b"
            ),
            {"k": kid, "b": actor_id(c, b)},
        )
    with pytest.raises(ValueError):
        simulate(engine, case, "restored")
    assert suspended(client, a) == [grant] and not scopes(client, a)
    with engine.begin() as c:
        c.execute(
            text(
                "UPDATE guardian_verifications SET state='suspended' WHERE child_id=:k AND account_id=:a"
            ),
            {"k": kid, "a": actor_id(c, a)},
        )
    post(client, a, WITHDRAW, req, 404)
    assert not review_list(client, a)["cases"] and not suspended(client, a)
    simulate(engine, case, "revoked")
    assert not scopes(client, b)


def test_expired_grant_and_unrelated_replay_cannot_affect_another_child(client, engine):
    a, b, grant, kid = granted(client, engine, 1290)
    with engine.begin() as c:
        c.execute(
            text("UPDATE child_managers SET ends_at=now() WHERE child_id=:k AND role='joint'"),
            {"k": kid},
        )
    post(client, a, WITHDRAW, withdrawal(grant), 404)
    assert not scopes(client, a) and not suspended(client, b)
    assert review_list(client, a)["cases"] == []


def test_independent_sleep_grant_remains_usable_during_and_after_withdrawal(client, engine):
    from .test_care_grants import GRANTS, SAMPLE, VIEW, answer, request_for
    from .test_elder_invitations import draft, respond, send_elder

    owner, _, grant, _ = granted(client, engine, 1370)
    elder = register(client, 1372)
    respond(client, elder, send_elder(client, owner, draft(client, owner, elder)))
    care = post(client, owner, GRANTS, request_for(client, owner, elder))
    answer(client, elder, care)
    case = post(client, owner, WITHDRAW, withdrawal(grant))
    scope = {"grantId": care["grantId"], "category": "sleep"}
    sample = post(client, elder, SAMPLE, scope | {"requestId": str(uuid4())})
    assert post(client, owner, VIEW, scope)["samples"] == [sample]
    simulate(engine, case, "revoked")
    assert post(client, owner, VIEW, scope)["samples"] == [sample]


def test_concurrent_retries_and_expiry_while_suspended(client, engine):
    owner, _, grant, kid = granted(client, engine, 1380)
    req = withdrawal(grant)
    with ThreadPoolExecutor(max_workers=2) as pool:
        results = list(pool.map(lambda _: post(client, owner, WITHDRAW, req), range(2)))
    assert results[0] == results[1]
    assert review_list(client, owner)["cases"] == [results[0]]
    with engine.begin() as conn:
        conn.execute(
            text("UPDATE child_managers SET ends_at=now() WHERE child_id=:k AND role='joint'"),
            {"k": kid},
        )
    with pytest.raises(ValueError):
        simulate(engine, results[0], "restored")
    assert not scopes(client, owner)
    simulate(engine, results[0], "revoked")
    assert home(client, owner)["children"][0]["canInviteJoint"]
