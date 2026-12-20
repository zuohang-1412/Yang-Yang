"""未生效的共同代管争议。任何复核结果都不能代替必要人的同意。"""

from concurrent.futures import ThreadPoolExecutor
from uuid import UUID, uuid4

import pytest
from sqlalchemy import text

from .support import bearer
from .test_child_authorizations import scopes
from .test_child_roles import actor_id, roles
from .test_guardian_reviews import inbox
from .test_invitations import register
from .test_parent_invitations import DECIDE, INVITE, decide, invitation, joint, payload, post, setup

REVIEWS = "/v1/child-reviews"
ACTIONS = REVIEWS + "/actions"


def review_list(client, user):
    result = client.get(REVIEWS, headers=bearer(user))
    assert result.status_code == 200 and result.headers["cache-control"] == "no-store"
    return result.json()


def filing(ref, reason="unreachable"):
    return {"requestId": str(uuid4()), "invitationId": ref, "reason": reason}


def action(case, name):
    return {
        "requestId": str(uuid4()),
        "caseId": case["caseId"],
        "version": case["version"],
        "action": name,
    }


def simulate(engine, case, decision):
    from .simulate_child_review import advance

    advance(engine, UUID(case["caseId"]), case["version"], decision)


def test_only_current_guardian_or_child_can_file_and_only_applicant_sees_progress(client, engine):
    a, b, ref, kid = joint(client, engine, 1100)
    outsider = register(client, 1102)
    assert client.get(REVIEWS).status_code == 401
    assert review_list(client, outsider) == {"proposals": [], "cases": []}
    req = filing(ref)
    post(client, outsider, REVIEWS, req, 404)
    post(client, a, REVIEWS, req | {"reason": "declined"}, 409)
    post(client, a, REVIEWS, req | {"qualificationProof": "不应接收真实资料"}, 422)
    (item,) = review_list(client, a)["proposals"]
    assert item["invitationId"] == ref and item["status"] == "pending"
    assert item["childName"] == "豆豆" and item["managerName"] == b["profile"]["nickname"]
    assert "childId" not in item and "accountId" not in item and "yangyangId" not in str(item)
    case = post(client, a, REVIEWS, req)
    assert case["status"] == "submitted" and case["version"] == 1
    assert post(client, a, REVIEWS, req) == case
    post(client, a, REVIEWS, req | {"reason": "qualification"}, 409)
    post(client, b, REVIEWS, filing(ref), 409)
    assert not inbox(client, a) and not inbox(client, b)
    assert review_list(client, b)["proposals"][0]["status"] == "paused"
    assert review_list(client, b)["cases"] == []
    post(client, b, ACTIONS, action(case, "supplement"), 404)
    decide(client, b, ref, "accept_joint", 409)
    post(client, a, INVITE, payload(client, a, b, "joint_basic"), 409)
    assert len(roles(client, a)[0]["managers"]) == 1
    simulate(engine, case, "needs_info")
    with engine.begin() as conn:
        conn.execute(
            text(
                "UPDATE guardian_verifications SET state='suspended' WHERE child_id=:k AND account_id=:a"
            ),
            {"k": kid, "a": actor_id(conn, a)},
        )
    assert review_list(client, a) == {"proposals": [], "cases": []}
    post(client, a, REVIEWS, req, 404)
    post(client, a, ACTIONS, action(case | {"version": 2}, "supplement"), 404)


def test_versioned_supplement_and_appeal_never_grant_or_restore_old_votes(client, engine):
    a, b, ref, _ = joint(client, engine, 1110)
    decide(client, a, ref, "approve")
    decide(client, b, ref, "oppose")
    assert review_list(client, a)["proposals"][0]["status"] == "declined"
    req = filing(ref, "declined")
    case = post(client, a, REVIEWS, req)
    post(client, a, ACTIONS, action(case, "supplement"), 409)
    post(client, a, ACTIONS, action(case, "close"), 422)
    with pytest.raises(ValueError):
        simulate(engine, case, "appealed")
    simulate(engine, case, "needs_info")
    with pytest.raises(ValueError):
        simulate(engine, case, "returned")
    post(client, a, ACTIONS, action(case, "supplement"), 409)
    case = review_list(client, a)["cases"][0]
    assert case["status"] == "needs_info"
    send = action(case, "supplement")
    case = post(client, a, ACTIONS, send)
    assert case["status"] == "supplemented"
    assert post(client, a, ACTIONS, send) == case
    post(client, a, ACTIONS, send | {"action": "appeal"}, 409)
    simulate(engine, case, "returned")
    case = review_list(client, a)["cases"][0]
    assert case["status"] == "returned"
    case = post(client, a, ACTIONS, action(case, "appeal"))
    assert case["status"] == "appealed"
    simulate(engine, case, "closed")
    (case,) = review_list(client, a)["cases"]
    assert case["version"] == 6 and case["status"] == "closed"
    assert [event["status"] for event in case["history"]] == [
        "submitted",
        "needs_info",
        "supplemented",
        "returned",
        "appealed",
        "closed",
    ]
    assert post(client, a, ACTIONS, send) == case
    assert not scopes(client, a) and not review_list(client, b)["proposals"]
    post(client, a, REVIEWS, filing(ref, "declined"), 409)
    new = post(client, a, INVITE, payload(client, a, b, "joint_basic"))["invitationId"]
    assert new != ref and not any(person["approved"] for person in inbox(client, a)[0]["reviewers"])


def test_subject_self_can_report_unclear_status_and_stale_id_does_not_stop_new_request(
    client, engine
):
    a, b, old, kid = joint(client, engine, 1120)
    decide(client, b, old, "decline")
    new = post(client, a, INVITE, payload(client, a, b, "joint_basic"))["invitationId"]
    post(client, a, REVIEWS, filing(old, "declined"), 409)
    assert [row["invitationId"] for row in review_list(client, a)["proposals"]] == [new]
    with engine.begin() as conn:
        conn.execute(
            text(
                "UPDATE guardian_verifications SET state='suspended' WHERE child_id=:k AND account_id=:a"
            ),
            {"k": kid, "a": actor_id(conn, b)},
        )
    decide(client, a, new, "approve", 409)
    assert not review_list(client, b)["proposals"]
    post(client, b, REVIEWS, filing(new, "qualification"), 404)
    # 模拟将来的本人已登录，沿用原档案，不通过亲属推断本人。
    me = register(client, 1122)
    with engine.begin() as conn:
        account = actor_id(conn, me)
        conn.execute(text("UPDATE people SET account_id=NULL WHERE account_id=:a"), {"a": account})
        conn.execute(
            text("UPDATE people SET account_id=:a WHERE person_id=:k"), {"a": account, "k": kid}
        )
    assert review_list(client, me)["proposals"][0]["status"] == "stale"
    assert post(client, me, REVIEWS, filing(new, "qualification"))["status"] == "submitted"
    assert not review_list(client, a)["cases"]


def test_unrelated_invitation_and_unverified_parent_cannot_be_used_for_review(client, engine):
    a, b, _ = setup(client, engine, 1130)
    post(client, a, REVIEWS, filing(invitation(client, b)), 404)
    a, b, ref, _ = joint(client, engine, 1132, two=False)
    assert not review_list(client, b)["proposals"]
    post(client, b, REVIEWS, filing(ref), 404)
    decide(client, a, ref, "withdraw")
    post(client, a, REVIEWS, filing(ref), 409)


def test_final_approval_and_review_cannot_both_succeed(client, engine):
    a, b, ref, _ = joint(client, engine, 1140)
    decide(client, b, ref, "accept_joint")
    decide(client, a, ref, "approve")
    with ThreadPoolExecutor(max_workers=2) as pool:
        vote = pool.submit(
            client.post,
            DECIDE,
            headers=bearer(b),
            json={"invitationId": ref, "decision": "approve"},
        )
        dispute = pool.submit(client.post, REVIEWS, headers=bearer(a), json=filing(ref))
        assert sorted([vote.result().status_code, dispute.result().status_code]) == [200, 409]
    assert bool(scopes(client, a)) != bool(review_list(client, a)["cases"])


def test_independent_grant_works_during_review_and_expiry_never_grants_management(client, engine):
    from .test_care_grants import GRANTS, SAMPLE, VIEW, answer, request_for
    from .test_elder_invitations import draft, respond, send_elder

    owner, other, ref, _ = joint(client, engine, 1150)
    elder = register(client, 1152)
    respond(client, elder, send_elder(client, owner, draft(client, owner, elder)))
    grant = post(client, owner, GRANTS, request_for(client, owner, elder))
    answer(client, elder, grant)
    with engine.begin() as conn:
        conn.execute(
            text("UPDATE parent_invitations SET expires_at=now() WHERE invitation_id=:r"),
            {"r": ref},
        )
    assert review_list(client, owner)["proposals"][0]["status"] == "expired"
    post(client, owner, REVIEWS, filing(ref))
    decide(client, other, ref, "accept_joint", 409)
    scope = {"grantId": grant["grantId"], "category": "sleep"}
    sample = post(client, elder, SAMPLE, scope | {"requestId": str(uuid4())})
    assert post(client, owner, VIEW, scope)["samples"] == [sample]
    assert not scopes(client, owner)


def test_concurrent_filing_and_supplement_do_not_duplicate_history(client, engine):
    a, _, ref, _ = joint(client, engine, 1160)
    req = filing(ref, "qualification")
    with ThreadPoolExecutor(max_workers=2) as pool:
        cases = list(pool.map(lambda _: post(client, a, REVIEWS, req), range(2)))
    assert cases[0] == cases[1]
    simulate(engine, cases[0], "needs_info")
    current = review_list(client, a)["cases"][0]
    with ThreadPoolExecutor(max_workers=2) as pool:
        results = list(
            pool.map(
                lambda _: (
                    client.post(
                        ACTIONS, headers=bearer(a), json=action(current, "supplement")
                    ).status_code
                ),
                range(2),
            )
        )
    assert sorted(results) == [200, 409]
    assert len(review_list(client, a)["cases"][0]["history"]) == 3


@pytest.mark.parametrize(
    ("n", "change"),
    [(1180, "version"), (1184, "revoked"), (1188, "suspended"), (1192, "expired"), (1196, "added")],
)
def test_unanswered_invitation_shows_roster_drift_before_any_decision(client, engine, n, change):
    from .test_child_roles import verify

    a, b, ref, kid = joint(client, engine, n)
    assert not inbox(client, a)[0]["needsRecheck"]
    assert review_list(client, a)["proposals"][0]["status"] == "pending"
    outside = register(client, n + 2)
    with engine.begin() as conn:
        if change == "added":
            verify(conn, kid, actor_id(conn, outside))
        else:
            params = {"k": kid, "b": actor_id(conn, b)}
            if change == "version":
                stmt = "UPDATE guardian_verifications SET version=version+1"
            elif change == "expired":
                stmt = "UPDATE guardian_verifications SET valid_until=now()"
            else:
                stmt = "UPDATE guardian_verifications SET state=:state"
                params["state"] = change
            conn.execute(text(stmt + " WHERE child_id=:k AND account_id=:b"), params)

    assert inbox(client, a)[0]["needsRecheck"]
    (item,) = review_list(client, a)["proposals"]
    assert item["invitationId"] == ref and item["status"] == "stale"
    assert "reviewers" not in item and outside["profile"]["nickname"] not in str(item)
    if change == "added":
        assert not inbox(client, outside)
        assert review_list(client, outside)["proposals"] == [item]
    with engine.connect() as conn:
        assert (
            conn.scalar(
                text("SELECT status FROM parent_invitations WHERE invitation_id=:i"), {"i": ref}
            )
            == "pending"
        )
    case = post(client, a, REVIEWS, filing(ref, "qualification"))
    assert case["status"] == "submitted" and not scopes(client, a)


def test_old_unreachable_form_rechecks_eligibility_before_creating_case(client, engine):
    a, b, ref, kid = joint(client, engine, 1200)
    old = filing(ref)
    with engine.begin() as conn:
        conn.execute(
            text(
                "UPDATE guardian_verifications SET version=version+1 WHERE child_id=:k AND account_id=:b"
            ),
            {"k": kid, "b": actor_id(conn, b)},
        )
    assert post(client, a, REVIEWS, old, 409)["code"] == "review_changed"
    assert not review_list(client, a)["cases"]
    assert inbox(client, a)[0]["needsRecheck"]
    req = filing(ref, "qualification")
    case = post(client, a, REVIEWS, req)
    assert post(client, a, REVIEWS, req) == case
    assert review_list(client, b)["proposals"][0]["status"] == "paused"


def test_terminal_reason_takes_precedence_over_later_qualification_changes(client, engine):
    a, b, ref, kid = joint(client, engine, 1204)
    decide(client, b, ref, "decline")
    with engine.begin() as conn:
        conn.execute(
            text("UPDATE guardian_verifications SET version=version+1 WHERE child_id=:k"),
            {"k": kid},
        )
    assert review_list(client, a)["proposals"][0]["status"] == "declined"
    assert post(client, a, REVIEWS, filing(ref, "declined"))["reason"] == "declined"


def test_primary_ends_while_waiting_cannot_appear_as_a_missing_reply(client, engine):
    _a, b, ref, kid = joint(client, engine, 1208)
    with engine.begin() as conn:
        conn.execute(
            text("UPDATE child_managers SET ends_at=now() WHERE child_id=:k AND role='primary'"),
            {"k": kid},
        )
    assert not inbox(client, b)
    assert review_list(client, b)["proposals"][0]["status"] == "stale"
    post(client, b, REVIEWS, filing(ref), 409)
    assert post(client, b, REVIEWS, filing(ref, "qualification"))["status"] == "submitted"
