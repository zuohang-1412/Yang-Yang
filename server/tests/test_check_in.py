import pytest
from sqlalchemy import text

from .conftest import isolated_database
from .support import bearer
from .test_child_registration import pair


@pytest.fixture
def engine():
    # Account numbers overlap parametrized home-join fixtures.
    with isolated_database() as db:
        yield db


def test_check_in(client, engine, monkeypatch):
    a, b, _ = pair(client, 8210)
    c, _, _ = pair(client, 8212)

    def scope(u):
        h = client.get("/v1/spaces", headers=bearer(u)).json()["items"][0]
        return {"family": h["familyId"], "member": h["member"]}

    x, y, z = map(scope, (a, b, c))

    def post(u, path, body, status=200):
        r = client.post("/v1/" + path, headers=bearer(u), json=body)
        assert r.status_code == status, r.text[:100]
        return r.json()

    r = post(a, "questions", x)["relation"]
    now = 1800000000
    monkeypatch.setattr("yangyang.family.questions.appointment_now", lambda: now)
    from uuid import uuid4

    key = str(uuid4())

    def act(action, user=a, home=x, status=200, target=key, kind="arrival"):
        return post(
            user,
            "questions/check-in",
            home
            | {
                "relation": r,
                "action": action,
                "requestId": target,
                "kind": kind,
                "point": "0.1234,0.5678" if action == "send" else "",
            },
            status,
        )

    act("send", c, z, 403)
    act("send", a, z, 403)
    first = act("send")
    assert act("send") == first
    assert act("read", b, y)["items"][0]["point"] == "0.1234,0.5678"
    act("cancel", c, z, 403)
    assert not act("cancel", b, y)["items"][0]["visible"]
    assert not act("send")["items"][0]["visible"]
    act("send", kind="departure", status=409)
    second = str(uuid4())
    act("send", target=second)
    act("cancel", target=second)
    act("send", target=str(uuid4()))
    now += 900
    rows = act("read", b, y)["items"]
    assert len(rows) == 3 and not any(i["visible"] for i in rows)
    with engine.connect() as conn:
        assert not conn.scalar(text("select count(*) from check_in where location is not null"))
        assert conn.scalar(text("select count(*) from check_in_audit")) == 5
        assert "arrival" not in str(conn.execute(text("select * from check_in")).all())
    with engine.begin() as conn:
        conn.execute(
            text(
                "insert into child_origins(child_id,created_by,birth_date,transfer) select person_id,account_id,'1990-01-01',json_build_object('state','pending') from people where person_id=(select person_id from memberships where member_ref=:m)"
            ),
            {"m": y["member"]},
        )
    act("read", status=403)
    act("send", b, y, 403, target=str(uuid4()))
    with engine.begin() as conn:
        conn.execute(text("update child_origins set transfer=json_build_object('state','done')"))
    act("send", target=str(uuid4()))
    stop = {"familyId": x["family"], "action": "stop", "rosterVersion": 1}
    post(a, "partnership", stop)
    act("read", b, y, 403)
    with engine.connect() as conn:
        assert not conn.scalar(text("select count(*) from check_in"))
    post(b, "partnership", stop | {"action": "end", "rosterVersion": 2})
    with engine.begin() as conn:
        conn.execute(
            text(
                "update partnerships set ended_at=null,first_stopped=null,second_stopped=null where family_id=:f"
            ),
            {"f": x["family"]},
        )

    # The public invitation flow currently prevents re-pairing the same two people.
    # Simulate a newly confirmed invitation in the same home, with identical members.
    with engine.begin() as conn:
        new_id = uuid4()
        conn.execute(
            text("""insert into partner_invitations
            (invitation_id,request_id,sender_id,recipient_id,intent,status,expires_at)
            select :new,gen_random_uuid(),sender_id,recipient_id,intent,status,expires_at
            from partner_invitations where invitation_id=:old"""),
            {"new": new_id, "old": r},
        )
        conn.execute(
            text("update partnerships set invitation_id=:new where family_id=:f"),
            {"new": new_id, "f": x["family"]},
        )
    act("send", status=403)
    r = str(new_id)
    assert not act("read")["items"]
