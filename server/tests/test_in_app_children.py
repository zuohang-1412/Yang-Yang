from concurrent.futures import ThreadPoolExecutor
from uuid import uuid4

import pytest
from sqlalchemy import text

from .support import bearer
from .test_child_registration import context, families, pair
from .test_child_roles import roles
from .test_invitations import register

FAMILY = "/v1/child-registrations/confirm"
SOLO = "/v1/solo-children/confirm"


def details():
    return {
        "requestId": str(uuid4()),
        "nickname": "豆豆",
        "parentRole": "mother",
        "guardianConsent": True,
    }


@pytest.fixture(autouse=True)
def enable(monkeypatch):
    monkeypatch.setenv("YY_TEST_CHILD_CONSENT", "1")


def test_explicit_consent_only_in_enabled_local_service(client, engine, monkeypatch):
    a, b, home = pair(client, 9801)
    outsider = register(client, 9803)
    body = context(home) | details()

    def post(who, data):
        return client.post(FAMILY, json=data, headers=bearer(who))

    assert client.post(FAMILY, json=body).status_code == 401
    assert post(outsider, body).status_code == 404
    for change in (
        {"guardianConsent": False},
        {"guardianConsent": 1},
        {"birthday": "2100-01-01"},
        {"birthday": "2025-02-29"},
        {"nickname": " "},
        {"nickname": "字" * 25},
        {"parentRole": "guardian"},
        {"guardian": True},
    ):
        assert post(a, body | change).status_code == 422
    assert post(a, {k: v for k, v in body.items() if k != "guardianConsent"}).status_code == 422
    monkeypatch.delenv("YY_TEST_CHILD_CONSENT")
    assert post(a, body).status_code == 403
    assert client.post(SOLO, json=details(), headers=bearer(outsider)).status_code == 403
    assert families(client, b)[0]["children"] == []
    assert families(client, a) == [home] and not families(client, outsider)


def test_confirmation_replay_and_privacy(client, engine):
    a, b, home = pair(client, 9804)
    body = context(home) | details() | {"birthday": "2024-02-29"}

    def submit(data):
        return client.post(FAMILY, json=data, headers=bearer(a))

    with ThreadPoolExecutor(max_workers=2) as pool:
        results = list(pool.map(submit, [body, body]))
    assert [x.status_code for x in results] == [200, 200]
    assert results[0].json() == results[1].json()
    assert submit(body | {"birthday": ""}).status_code == 409
    assert submit(body | {"requestId": str(uuid4())}).json()["code"] == "roster_changed"
    assert len(families(client, b)[0]["children"]) == 1
    assert "2024-02-29" not in str(families(client, b))
    assert not roles(client, b)
    assert roles(client, a)[0]["guardians"] == []
    assert roles(client, a)[0]["managers"][0]["role"] == "primary"
    with engine.connect() as conn:
        assert conn.execute(
            text("""SELECT count(*),count(used_at),min(birth_date)::text
          FROM child_registration_consents c JOIN child_origins USING(child_id)
          WHERE c.family_id=:h"""),
            {"h": home["familyId"]},
        ).one() == (1, 1, "2024-02-29")


def test_solo_creates_one_family_only_on_confirmation(client):
    user = register(client, 9806)
    body = details()
    for _ in range(2):
        assert client.post(SOLO, json=body, headers=bearer(user)).status_code == 200
    assert len(families(client, user)) == 1
    assert client.post(SOLO, json=details(), headers=bearer(user)).json()["code"] == "existing_home"
    assert len(families(client, user)[0]["children"]) == 1


def test_parent_invite_requires_explicit_target(client):
    a, b, home = pair(client, 9807)
    body = context(home) | details() | {"recipientId": b["profile"]["yangyangId"]}
    for _ in range(2):
        assert client.post(FAMILY, json=body, headers=bearer(a)).status_code == 200
    (item,) = families(client, b)[0]["children"]
    assert len(item["parentInvitations"]) == 1 and not roles(client, b)


@pytest.mark.parametrize("invite", [True, False])
def test_next_child_live_eligibility(client, engine, invite):
    from .test_child_roles import actor_id, manage
    from .test_families import ACCEPT, send
    from .test_new_home import register as new_home_user
    from .test_parent_invitations import DECIDE, invitation, post, public

    # 与日历用例隔离，沿用新家测试的独立虚构号段。
    a, b = [new_home_user(client, n + 2 * int(invite)) for n in (9851, 9852)]
    post(client, b, ACCEPT, send(client, a, b))
    (home,) = families(client, a)
    body = context(home) | details() | {"nickname": "暖暖", "birthday": "2025-01-01"}
    if invite:
        body["recipientId"] = public(b)
    with engine.begin() as c:
        kid = c.scalar(
            text("select person_id from people where account_id=:a"), {"a": actor_id(c, a)}
        )
        c.execute(
            text(
                "insert into child_origins(child_id,created_by,birth_date,transfer) "
                "values(:kid,:a,current_date,:state)"
            ),
            {"kid": kid, "a": actor_id(c, a), "state": '{"state":"done"}'},
        )

    def status(state):
        with engine.begin() as c:
            c.execute(
                text(
                    "update child_origins set birth_date='2000-01-01',transfer=:state "
                    "where child_id=:kid"
                ),
                {"kid": kid, "state": state},
            )

    post(client, a, FAMILY, body, 409)
    with engine.begin() as c:
        c.execute(
            text("update child_origins set birth_date='2000-01-01' where child_id=:kid"),
            {"kid": kid},
        )
        manage(c, kid, actor_id(c, b))
    post(client, a, FAMILY, body, 409)
    with engine.begin() as c:
        c.execute(text("delete from child_managers where child_id=:kid"), {"kid": kid})
    status("{}")
    post(client, a, FAMILY, body, 409)
    status('{"state":"done"}')
    with ThreadPoolExecutor(2) as pool:
        results = list(pool.map(lambda _: post(client, a, FAMILY, body), range(2)))
    assert results[0] == results[1]
    with engine.begin() as c:
        assert c.execute(
            text(
                "select count(*),count(account_id) from memberships join people using(person_id) where family_id=:f"
            ),
            {"f": home["familyId"]},
        ).one() == (3, 2)
        other = c.scalar(
            text(
                "insert into families(family_id,name) values(gen_random_uuid(),'原家') returning family_id"
            )
        )
        c.execute(
            text(
                "insert into memberships(family_id,person_id,manages_roster) values(:f,:kid,true)"
            ),
            {"f": other, "kid": kid},
        )
    replay = body | {"familyId": str(other)}
    post(client, a, FAMILY, replay, 404 if invite else 409)
    with engine.begin() as c:
        c.execute(
            text(
                "update memberships set manages_roster=false where family_id=:f and person_id=:kid"
            ),
            {"f": home["familyId"], "kid": kid},
        )
    post(client, a, FAMILY, body, 404)
    with engine.begin() as c:
        c.execute(
            text(
                "update memberships set manages_roster=true where family_id=:f and person_id=:kid"
            ),
            {"f": home["familyId"], "kid": kid},
        )
    assert len(families(client, a)[0]["children"]) == 1
    status("{}")
    post(client, a, FAMILY, body, 409)
    if invite:
        decision = {"invitationId": invitation(client, b), "decision": "father"}
        post(client, b, DECIDE, decision, 409)
        assert not roles(client, b)
        post(client, b, DECIDE, decision | {"decision": "decline"})
    status('{"state":"done"}')
    twin = body | context(families(client, a)[0]) | {"requestId": str(uuid4())}
    post(client, a, FAMILY, twin)
    assert len(families(client, a)[0]["children"]) == 2
