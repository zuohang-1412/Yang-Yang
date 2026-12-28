from concurrent.futures import ThreadPoolExecutor
from uuid import uuid4

import pytest
from sqlalchemy import text

from .conftest import isolated_database
from .support import bearer, credentials
from .test_child_registration import pair


@pytest.fixture
def engine():
    # Account numbers overlap parametrized home-join fixtures.
    with isolated_database() as db:
        yield db


def test_questions(client, engine, monkeypatch):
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

    def read(u, s, status=200):
        return post(u, "questions", s, status)

    def write(u, s, status=200):
        return post(u, "questions/choose", s, status)

    first = read(a, x)
    blank = read(b, y)

    def draft(scope, board, answer):
        return scope | {
            "relation": board["relation"],
            "day": board["day"],
            "answer": answer,
            "action": "answer",
        }

    p = draft(x, first, "虚构春天")
    q = draft(y, blank, "虚构秋天")
    untrusted = client.post("/v1/sessions", json=credentials(8210) | {"device": "android"}).json()
    read(untrusted, x, 403)
    write(untrusted, p, 403)
    read(c, x, 403)
    read(b, x, 403)
    write(c, p | z, 403)
    write(a, p | {"answer": "  "}, 422)
    with ThreadPoolExecutor(2) as pool:
        list(pool.map(lambda _: write(a, p), range(3)))
    assert read(b, y) == blank
    assert not read(a, x)["peer"]
    write(a, p | {"answer": "另一份"}, 409)
    write(b, q)
    assert read(a, x)["peer"] == q["answer"]
    assert read(b, y)["peer"] == p["answer"]
    with engine.begin() as conn:
        rows = (
            conn.execute(
                text("select answer from daily_choice where relation=:r"), {"r": p["relation"]}
            )
            .scalars()
            .all()
        )
        assert len(rows) == 2 and all(
            isinstance(v, bytes) and "虚构".encode() not in v for v in rows
        )
        assert (
            conn.scalar(
                text("select count(*) from question_access where relation=:r and action='reveal'"),
                {"r": p["relation"]},
            )
            == 2
        )
        conn.execute(
            text(
                "update people set account_id=null where person_id=(select person_id from memberships where member_ref=:m)"
            ),
            {"m": y["member"]},
        )
    read(a, x, 403)
    with engine.begin() as conn:
        conn.execute(
            text(
                "update people set account_id=(select account_id from accounts where public_id=:id) where person_id=(select person_id from memberships where member_ref=:m)"
            ),
            {"m": y["member"], "id": b["profile"]["yangyangId"]},
        )
        conn.execute(
            text(
                "insert into child_origins(child_id,created_by,birth_date,transfer) select person_id,account_id,'1990-01-01',json_build_object('state','done') from people where person_id=(select person_id from memberships where member_ref=:m)"
            ),
            {"m": y["member"]},
        )
    assert read(b, y)["peer"] == p["answer"]
    skip = p | {"action": "skip", "answer": ""}
    write(a, skip)
    write(a, skip)
    write(a, p, 409)
    assert not read(b, y)["peer"] and not read(a, x)["mine"]
    from yangyang.family import questions

    monkeypatch.setattr(questions, "today", lambda: "2099-02-01")
    write(b, q, 409)
    assert not read(a, x)["skipped"]
    with engine.begin() as conn:
        assert not conn.scalar(
            text("select count(*) from daily_choice where relation=:r"), {"r": p["relation"]}
        )
    with ThreadPoolExecutor(2) as pool:
        future = pool.submit(write, a, skip | {"day": "2099-02-01"})
        r = client.post("/v1/questions/choose", headers=bearer(a), json=p | {"day": "2099-02-01"})
        assert r.status_code in (200, 409)
        future.result()
    assert read(a, x)["skipped"]
    write(b, q | {"day": "2099-02-01"})
    assert not read(a, x)["peer"] and not read(b, y)["peer"]
    monkeypatch.setattr(questions, "today", lambda: "2099-02-02")
    p["day"] = q["day"] = "2099-02-02"
    with ThreadPoolExecutor(2) as pool:
        list(pool.map(write, (a, b), (p, q)))
    assert read(a, x)["peer"] == q["answer"]
    stop = {"familyId": x["family"], "action": "stop", "rosterVersion": 1}
    post(a, "partnership", stop)
    with engine.begin() as conn:
        assert not conn.scalar(
            text("select count(*) from daily_choice where relation=:r"), {"r": p["relation"]}
        )
    read(b, y, 403)
    write(a, p, 403)
    post(b, "partnership", stop | {"action": "end", "rosterVersion": 2})
    read(a, x, 403)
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
            {"new": new_id, "old": p["relation"]},
        )
        conn.execute(
            text("update partnerships set invitation_id=:new where family_id=:f"),
            {"new": new_id, "f": x["family"]},
        )

    assert not read(a, x)["mine"] and not read(b, y)["peer"]
    write(a, p, 403)
