from concurrent.futures import ThreadPoolExecutor
from uuid import uuid4

import pytest
from sqlalchemy import text

from .support import bearer
from .test_child_roles import actor_id, roles
from .test_families import ACCEPT, families, send
from .test_invitations import register

CHECK = "/v1/child-registration-checks"
CREATE = "/v1/child-registrations"


def pair(client, n):
    a, b = [register(client, i) for i in (n, n + 1)]
    result = client.post(ACCEPT, json=send(client, a, b), headers=bearer(b))
    assert result.status_code == 200
    home = families(client, a)[0]
    assert home["children"] == [] and home["rosterVersion"] == 1
    return a, b, home


def permit(engine, actor, home):
    consent_id = str(uuid4())
    with engine.begin() as conn:
        conn.execute(
            text("""INSERT INTO child_registration_consents(consent_id,family_id,account_id,expires_at)
            VALUES(:id,:family,:actor,now()+interval '30 minutes')"""),
            {"id": consent_id, "family": home["familyId"], "actor": actor_id(conn, actor)},
        )
    return consent_id


def context(home):
    return {"familyId": home["familyId"], "rosterVersion": home["rosterVersion"]}


def form(client, engine, user, home, role="mother"):
    consent_id = permit(engine, user, home)
    result = client.post(CHECK, json=context(home), headers=bearer(user))
    assert result.status_code == 200
    assert result.json()["consentId"] == consent_id
    return context(home) | {
        "consentId": consent_id,
        "requestId": str(uuid4()),
        "nickname": "豆豆",
        "parentRole": role,
    }


def test_register_one_child_no_implicit_guardian_or_partner_rights(client, engine):
    a, b, home = pair(client, 201)
    outsider = register(client, 203)
    assert client.post(CHECK, json=context(home)).status_code == 401
    assert client.post(CHECK, json=context(home), headers=bearer(outsider)).status_code == 404
    assert client.post(CHECK, json=context(home), headers=bearer(a)).status_code == 409
    body = form(client, engine, a, home)
    assert client.post(CREATE, json=body).status_code == 401
    assert client.post(CREATE, json=body, headers=bearer(outsider)).status_code == 404
    assert client.post(CREATE, json=body, headers=bearer(b)).status_code == 409
    for change in (
        {"nickname": " "},
        {"nickname": "a" * 25},
        {"parentRole": "guardian"},
        {"guardian": True},
    ):
        assert client.post(CREATE, json=body | change, headers=bearer(a)).status_code == 422
    assert families(client, a) == [home]
    with ThreadPoolExecutor(max_workers=3) as pool:
        replies = list(
            pool.map(lambda _: client.post(CREATE, json=body, headers=bearer(a)), range(3))
        )
    assert [r.status_code for r in replies] == [200] * 3
    assert replies[0].json() == replies[1].json() == replies[2].json()
    assert (
        client.post(CREATE, json=body | {"nickname": "暖暖"}, headers=bearer(a)).status_code == 409
    )
    for viewer in (a, b):
        current = families(client, viewer)[0]
        assert current["rosterVersion"] == 2
        assert len(current["members"]) == 2
        (summary,) = current["children"]
        assert summary["nickname"] == "豆豆"
        assert summary["parentNickname"] == a["profile"]["nickname"]
        assert summary["parentRole"] == "mother"
        assert summary["otherParents"] == summary["parentInvitations"] == []
        assert summary["canInviteParent"] is (viewer == a)
        assert not summary["canInviteJoint"]
    assert not roles(client, b)
    assert roles(client, a) == [
        {
            "childName": "豆豆",
            "guardians": [],
            "canConfirmAsGuardian": False,
            "managers": [{"nickname": a["profile"]["nickname"], "isMe": True, "role": "primary"}],
        }
    ]
    assert families(client, outsider) == []
    with engine.connect() as conn:
        assert conn.execute(
            text("""SELECT count(*),count(p.account_id),count(distinct m.person_id)
            FROM memberships m JOIN people p USING(person_id) WHERE family_id=:f"""),
            {"f": home["familyId"]},
        ).one() == (3, 2, 3)
        child_id = conn.scalar(
            text("""SELECT p.person_id FROM people p JOIN memberships m USING(person_id)
                    WHERE family_id=:f AND p.account_id IS NULL"""),
            {"f": home["familyId"]},
        )
        assert child_id
    assert (
        client.post(
            "/v1/partner-candidates", json={"yangyangId": str(child_id)}, headers=bearer(b)
        ).status_code
        == 422
    )
    assert (
        client.post(
            CREATE, json=body | {"requestId": str(uuid4()), "rosterVersion": 2}, headers=bearer(a)
        ).status_code
        == 409
    )


def test_conflicting_adults_recheck_before_creating_a_second_child(client, engine):
    a, b, home = pair(client, 204)
    requests = [(a, form(client, engine, a, home)), (b, form(client, engine, b, home, "father"))]

    def submit(pair):
        actor, payload = pair
        return client.post(CREATE, json=payload, headers=bearer(actor))

    with ThreadPoolExecutor(max_workers=2) as pool:
        results = list(pool.map(submit, requests))
    assert sorted(r.status_code for r in results) == [200, 409]
    loser = next(i for i, r in enumerate(results) if r.status_code == 409)
    assert results[loser].json()["code"] == "roster_changed"
    actor, body = requests[loser]
    latest = families(client, actor)[0]
    assert len(latest["children"]) == 1 and not roles(client, actor)
    # 核对新名单后才按新版本明确提交，同名双胞胎允许分别建档。
    updated = body | context(latest) | {"requestId": str(uuid4())}
    assert submit((actor, updated)).status_code == 200
    assert len(families(client, a)[0]["children"]) == 2
    assert len(roles(client, a)) == len(roles(client, b)) == 1


@pytest.mark.parametrize("issue,n", [("revoked", 206), ("expired", 208), ("demoted", 210)])
def test_recheck_consent_and_rights_at_commit(client, engine, issue, n):
    a, b, home = pair(client, n)
    body = form(client, engine, a, home)
    with engine.begin() as conn:
        if issue == "demoted":
            conn.execute(
                text("UPDATE memberships SET manages_roster=false WHERE family_id=:f"),
                {"f": home["familyId"]},
            )
        else:
            column = {"revoked": "revoked_at", "expired": "expires_at"}[issue]
            conn.execute(
                text(f"UPDATE child_registration_consents SET {column}=now() WHERE consent_id=:id"),
                {"id": body["consentId"]},
            )
    assert client.post(CREATE, json=body, headers=bearer(a)).status_code in (404, 409)
    assert families(client, b)[0]["children"] == []
    assert not roles(client, a)


def test_demo_grant_one_at_a_time(client, engine):
    from .seed_registration_consent import seed

    a, b, home = pair(client, 212)
    public_id = a["profile"]["yangyangId"]
    seed(engine, public_id)
    with pytest.raises(ValueError):
        seed(engine, public_id)
    assert client.post(CHECK, json=context(home), headers=bearer(a)).status_code == 200
    assert client.post(CHECK, json=context(home), headers=bearer(b)).status_code == 409


def test_failure_creates_no_orphan_and_preserves_consent(client, engine):
    from sqlalchemy.exc import IntegrityError

    a, b, home = pair(client, 214)
    body = form(client, engine, a, home)

    def snapshot():
        with engine.connect() as conn:
            return conn.execute(
                text("""SELECT
                (SELECT count(*) FROM people),
                (SELECT count(*) FROM memberships),
                (SELECT count(*) FROM child_origins),
                (SELECT count(*) FROM child_managers),
                (SELECT count(*) FROM parent_links),
                (SELECT count(*) FROM child_registration_consents WHERE used_at IS NOT NULL)
            """)
            ).one()

    before = snapshot()
    with engine.begin() as conn:
        conn.execute(
            text(
                "ALTER TABLE parent_links ADD CONSTRAINT reject_test_link CHECK (role IS NULL) NOT VALID"
            )
        )
    try:
        with pytest.raises(IntegrityError, match="reject_test_link"):
            client.post(CREATE, json=body, headers=bearer(a))
    finally:
        with engine.begin() as conn:
            conn.execute(text("ALTER TABLE parent_links DROP CONSTRAINT reject_test_link"))
    assert snapshot() == before
    assert families(client, a) == [home] and families(client, b)[0]["children"] == []
    assert client.post(CREATE, json=body, headers=bearer(a)).status_code == 200
    assert snapshot() == tuple(value + 1 for value in before)
