"""验证孩子本人和有效监护人能核对共同代管范围，不预设复核期间权限状态。"""

from sqlalchemy import text

from .support import bearer
from .test_child_roles import actor_id, child, manage, verify
from .test_invitations import register
from .test_parent_invitations import decide, joint

AUTHORIZATIONS = "/v1/child-authorizations"


def scopes(client, user):
    result = client.get(AUTHORIZATIONS, headers=bearer(user))
    assert result.status_code == 200
    assert result.headers["cache-control"] == "no-store"
    return result.json()["items"]


def test_child_can_check_own_joint_scope_without_sibling_details(client, engine):
    kid, guardian, helper, outsider = [register(client, i) for i in (961, 962, 963, 964)]
    with engine.begin() as conn:
        me = conn.scalar(
            text("SELECT person_id FROM people WHERE account_id=:id"), {"id": actor_id(conn, kid)}
        )
        sibling = child(conn, "另一位孩子")
        for subject in (me, sibling):
            manage(conn, subject, actor_id(conn, guardian))
            manage(conn, subject, actor_id(conn, helper), "joint")
            verify(conn, subject, actor_id(conn, guardian))
    assert client.get(AUTHORIZATIONS).status_code == 401
    (mine,) = scopes(client, kid)
    assert mine["childName"] == kid["profile"]["nickname"]
    assert mine["managerName"] == helper["profile"]["nickname"]
    assert mine["scope"] == "joint_basic"
    assert all(
        s not in str(mine) for s in ["另一位孩子", "familyId", "childId", "yangyangId", "accountId"]
    )
    assert {item["childName"] for item in scopes(client, guardian)} == {
        kid["profile"]["nickname"],
        "另一位孩子",
    }
    assert not scopes(client, outsider)
    with engine.begin() as conn:
        conn.execute(
            text(
                "UPDATE guardian_verifications SET state='suspended',version=version+1 WHERE child_id=:kid"
            ),
            {"kid": me},
        )
    assert [item["childName"] for item in scopes(client, guardian)] == ["另一位孩子"]
    assert scopes(client, kid) == [mine]


def test_only_effective_joint_scope_is_shown_and_expiry_is_respected(client, engine):
    owner, second, ref, kid = joint(client, engine, 965)
    assert not scopes(client, owner)
    decide(client, second, ref, "accept_joint")
    decide(client, owner, ref, "approve")
    assert not scopes(client, second)
    decide(client, second, ref, "approve")
    (row,) = scopes(client, owner)
    assert row["childName"] == "豆豆" and row["managerName"] == second["profile"]["nickname"]
    assert row["scope"] == "joint_basic"
    with engine.begin() as conn:
        conn.execute(
            text("UPDATE child_managers SET ends_at=now() WHERE child_id=:kid AND role='joint'"),
            {"kid": kid},
        )
    assert not scopes(client, owner) and not scopes(client, second)


def test_identical_profiles_have_distinct_stable_authorizations(client, engine):
    guardian, manager = [register(client, n) for n in (1170, 1171)]
    with engine.begin() as conn:
        for _ in range(2):
            kid = child(conn, "双双")
            verify(conn, kid, actor_id(conn, guardian))
            manage(conn, kid, actor_id(conn, manager), "joint")
    first, second = scopes(client, guardian)
    assert first["startsAt"] == second["startsAt"]
    assert first["authorizationRef"] != second["authorizationRef"]
    assert scopes(client, guardian) == [first, second]
    assert not scopes(client, manager)
