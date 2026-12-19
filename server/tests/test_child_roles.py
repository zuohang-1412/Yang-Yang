from uuid import uuid4

import pytest
from sqlalchemy import text

from .seed_child_roles import seed
from .support import bearer
from .test_families import ACCEPT, send
from .test_invitations import register

ROLES = "/v1/child-roles"


def roles(client, user):
    reply = client.get(ROLES, headers=bearer(user))
    assert reply.status_code == 200
    assert reply.headers["cache-control"] == "no-store"
    return reply.json()["items"]


def actor_id(conn, user):
    return conn.scalar(
        text("SELECT account_id FROM accounts WHERE public_id=:id"),
        {"id": user["profile"]["yangyangId"]},
    )


def child(conn, nickname):
    uid = uuid4()
    conn.execute(
        text("INSERT INTO people(person_id,nickname) VALUES (:id,:name)"),
        {"id": uid, "name": nickname},
    )
    return uid


def verify(conn, person, actor, status="verified"):
    conn.execute(
        text("""INSERT INTO guardian_verifications(child_id,account_id,state,version,verified_at)
        VALUES (:child,:actor,:status,1,now())"""),
        {"child": person, "actor": actor, "status": status},
    )


def manage(conn, person, actor, role="primary"):
    conn.execute(
        text("""INSERT INTO child_managers(child_id,account_id,role,starts_at)
        VALUES (:child,:actor,:role,now())"""),
        {"child": person, "actor": actor, "role": role},
    )


def test_no_roles_inherited_from_family_or_session(client, engine):
    guardian, other, outsider = [register(client, n) for n in (101, 102, 103)]
    assert client.get(ROLES).status_code == 401
    body = send(client, guardian, other)
    family = client.post(ACCEPT, json=body, headers=bearer(other)).json()
    with engine.begin() as conn:
        kid = child(conn, "豆豆")
        conn.execute(
            text("""INSERT INTO memberships(family_id,person_id,manages_roster)
            VALUES (:family,:kid,false)"""),
            {"family": family["familyId"], "kid": kid},
        )
        verify(conn, kid, actor_id(conn, guardian))
        manage(conn, kid, actor_id(conn, guardian))
    # 另一方同时为有效监护人的伴侣与名单管理员，不能据此取得孩子授权。
    assert roles(client, other) == roles(client, outsider) == []
    assert client.get(ROLES, params={"childId": str(kid)}, headers=bearer(outsider)).json() == {
        "items": []
    }
    assert (
        client.post(
            ROLES, json={"childId": str(kid), "state": "verified"}, headers=bearer(other)
        ).status_code
        == 405
    )
    assert roles(client, guardian) == [
        {
            "childName": "豆豆",
            "canConfirmAsGuardian": True,
            "guardians": [{"nickname": "家人101", "isMe": True}],
            "managers": [{"nickname": "家人101", "isMe": True, "role": "primary"}],
        }
    ]


def test_per_child_manager_and_guardian_are_independent(client, engine):
    creator, guardian, pending = [register(client, n) for n in (104, 105, 106)]
    with engine.begin() as conn:
        first, second = child(conn, "豆豆"), child(conn, "暖暖")
        a, b, c = [actor_id(conn, user) for user in (creator, guardian, pending)]
        manage(conn, first, a)
        manage(conn, first, b, "joint")
        verify(conn, first, b)
        verify(conn, first, c, "pending")
        manage(conn, second, b)
        verify(conn, second, a)
    first_home, second_home = sorted(
        roles(client, creator), key=lambda row: row["childName"], reverse=True
    )
    assert first_home == {
        "childName": "豆豆",
        "canConfirmAsGuardian": False,
        "guardians": [{"nickname": "家人105", "isMe": False}],
        "managers": [
            {"nickname": "家人104", "isMe": True, "role": "primary"},
            {"nickname": "家人105", "isMe": False, "role": "joint"},
        ],
    }
    assert second_home["childName"] == "暖暖" and second_home["canConfirmAsGuardian"]
    assert second_home["managers"] == [{"nickname": "家人105", "isMe": False, "role": "primary"}]
    assert roles(client, pending) == []
    b_roles = {row["childName"]: row["canConfirmAsGuardian"] for row in roles(client, guardian)}
    assert b_roles == {"豆豆": True, "暖暖": False}
    with engine.begin() as conn:
        conn.execute(
            text(
                "UPDATE guardian_verifications SET state='suspended',version=2 WHERE child_id=:id AND account_id=:actor"
            ),
            {"id": first, "actor": b},
        )
        conn.execute(
            text(
                "UPDATE child_managers SET ends_at=now() WHERE child_id=:id AND account_id=:actor"
            ),
            {"id": first, "actor": a},
        )
    assert [r["childName"] for r in roles(client, creator)] == ["暖暖"]
    row = next(r for r in roles(client, guardian) if r["childName"] == "豆豆")
    assert row["guardians"] == [] and not row["canConfirmAsGuardian"]


def test_expired_or_disabled_guardians_are_not_eligible(client, engine):
    manager, a, b, c = [register(client, n) for n in (107, 108, 109, 110)]
    with engine.begin() as conn:
        kid = child(conn, "果果")
        manage(conn, kid, actor_id(conn, manager))
        for u in (a, b, c):
            verify(conn, kid, actor_id(conn, u))
        conn.execute(
            text(
                "UPDATE guardian_verifications SET verified_at=now()-interval '1 day',valid_until=now() WHERE account_id=:a"
            ),
            {"a": actor_id(conn, a)},
        )
        conn.execute(
            text("UPDATE accounts SET active=false WHERE account_id=:b"), {"b": actor_id(conn, b)}
        )
        conn.execute(
            text("UPDATE guardian_verifications SET state='revoked',version=2 WHERE account_id=:c"),
            {"c": actor_id(conn, c)},
        )
    assert roles(client, a) == roles(client, c) == []
    data = roles(client, manager)
    assert len(data) == 1 and data[0]["guardians"] == [] and not data[0]["canConfirmAsGuardian"]


def test_demo_seeds_only_new_children(client, engine):
    a, b = [register(client, n) for n in (111, 112)]
    first, second = a["profile"]["yangyangId"], b["profile"]["yangyangId"]
    with pytest.raises(ValueError):
        seed(engine, first, first)
    assert not roles(client, a)
    seed(engine, first, second)
    assert {r["childName"]: r["canConfirmAsGuardian"] for r in roles(client, a)} == {
        "豆豆": False,
        "暖暖": True,
    }
    assert {r["childName"]: r["canConfirmAsGuardian"] for r in roles(client, b)} == {
        "豆豆": True,
        "暖暖": False,
    }
    with pytest.raises(ValueError):
        seed(engine, first, second)
    assert len(roles(client, b)) == 2


@pytest.mark.parametrize("source", ["creator", "partner", "roster"])
def test_one_indirect_role_cannot_grant_confirmation(client, engine, source):
    start = {"creator": 121, "partner": 123, "roster": 125}[source]
    parent, viewer = [register(client, n) for n in (start, start + 1)]
    if source == "partner":
        body = send(client, parent, viewer)
        reply = client.post(ACCEPT, json=body, headers=bearer(viewer))
        family_id = reply.json()["familyId"]
    else:
        family_id = uuid4()
    with engine.begin() as conn:
        a, b = actor_id(conn, parent), actor_id(conn, viewer)
        kid = child(conn, "小树")
        verify(conn, kid, a)
        manage(conn, kid, a)
        conn.execute(
            text("INSERT INTO child_origins(child_id,created_by) VALUES(:kid,:actor)"),
            {"kid": kid, "actor": b if source == "creator" else a},
        )
        if source == "partner":
            conn.execute(
                text("""UPDATE memberships SET manages_roster=false WHERE family_id=:f
                             AND person_id=(SELECT person_id FROM people WHERE account_id=:b)"""),
                {"f": family_id, "b": b},
            )
        else:
            conn.execute(
                text("INSERT INTO families(family_id,name) VALUES(:f,'测试家庭')"), {"f": family_id}
            )
            conn.execute(
                text("""INSERT INTO memberships(family_id,person_id,manages_roster)
                         SELECT :f,person_id,:roster FROM people WHERE account_id in (:a,:b)"""),
                {"f": family_id, "a": a, "b": b, "roster": source == "roster"},
            )
        conn.execute(
            text(
                "INSERT INTO memberships(family_id,person_id,manages_roster) VALUES(:f,:kid,false)"
            ),
            {"f": family_id, "kid": kid},
        )
    assert roles(client, viewer) == []
    with engine.begin() as conn:
        manage(conn, kid, b, "joint")
    (row,) = roles(client, viewer)
    assert not row["canConfirmAsGuardian"]
    assert row["guardians"] == [{"nickname": parent["profile"]["nickname"], "isMe": False}]


def test_bound_child_sees_only_their_own_roster(client, engine):
    parent, kid = [register(client, n) for n in (131, 132)]
    with engine.begin() as conn:
        account = actor_id(conn, kid)
        person = conn.scalar(
            text("SELECT person_id FROM people WHERE account_id=:id"), {"id": account}
        )
        sibling = child(conn, "另一位孩子")
        for child_id in (person, sibling):
            verify(conn, child_id, actor_id(conn, parent))
            manage(conn, child_id, actor_id(conn, parent))
    assert len(roles(client, parent)) == 2
    (viewer,) = roles(client, kid)
    assert viewer["childName"] == kid["profile"]["nickname"]
    assert viewer["guardians"] == [{"nickname": parent["profile"]["nickname"], "isMe": False}]
    assert not viewer["canConfirmAsGuardian"]
