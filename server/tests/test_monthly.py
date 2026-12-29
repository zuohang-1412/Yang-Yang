import base64
import io
from hashlib import sha256
from uuid import uuid4

import pytest
from PIL import Image
from sqlalchemy import text

from .conftest import isolated_database
from .support import bearer
from .test_child_registration import pair


@pytest.fixture
def engine():
    # Account numbers overlap parametrized home-join fixtures.
    with isolated_database() as db:
        yield db


def test_monthly(client, engine, monkeypatch):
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

    from yangyang.family import questions

    monkeypatch.setattr(questions, "today", lambda: "2026-12-31")
    relation = post(a, "questions", x)["relation"]

    def report(u=a, s=x, action="list", item=None, status=200, month="2026-12"):
        return post(
            u,
            "questions/monthly",
            s
            | {
                "relation": relation,
                "month": month,
                "action": action,
                "source": item["source"] if item else "",
                "revision": item["revision"] if item else 0,
            },
            status,
        )

    report(c, z, status=403)
    report(a, y, status=403)
    assert not report()["items"]
    for u, s in [(a, x), (b, y)]:
        post(
            u,
            "questions/choose",
            s
            | {"relation": relation, "day": "2026-12-31", "action": "answer", "answer": "绝密回答"},
        )
    (item,) = report()["items"]
    assert "绝密回答" not in str(item)
    report(a, x, "agree", item)
    assert not report(action="export")["items"]
    report(b, y, "agree", item)
    assert len(report(action="export")["items"]) == 1
    monkeypatch.setattr(questions, "today", lambda: "2027-01-01")
    assert not report(month="2027-01")["items"]
    (saved,) = report(action="export")["items"]
    assert "共同作答" in saved["label"]
    report(a, x, "cancel", saved)
    assert not report(b, y, "export")["items"]
    assert not report()["items"]
    with engine.begin() as conn:
        assert not conn.scalar(text("select count(*) from daily_choice"))

    def answer(day, both):
        monkeypatch.setattr(questions, "today", lambda: day)
        for user, scope in ((a, x), (b, y)):
            post(
                user,
                "questions/choose",
                scope
                | {"relation": relation, "action": "answer", "day": day, "answer": "绝密回答"},
            )
        (item,) = report(month=day[:7])["items"]
        report(a, x, "agree", item, month=day[:7])
        if both:
            report(b, y, "agree", item, month=day[:7])

    answer("2027-01-02", False)
    answer("2027-01-03", True)
    post(
        b,
        "questions/choose",
        y | {"relation": relation, "action": "skip", "day": "2027-01-03", "answer": ""},
    )
    monkeypatch.setattr(questions, "today", lambda: "2027-01-04")
    assert not report(month="2027-01")["items"]
    key = str(uuid4())
    for user, scope, action, revision in [
        (a, x, "add", 0),
        (a, x, "plan", 0),
        (b, y, "accept", 1),
        (a, x, "finish", 2),
    ]:
        post(
            user,
            "questions/wishes",
            scope
            | {
                "relation": relation,
                "ref": key,
                "title": "虚构踏青",
                "day": "2027-01-04",
                "action": action,
                "revision": revision,
            },
        )
    (wish,) = report(month="2027-01")["items"]
    report(a, x, "agree", wish, month="2027-01")
    report(b, y, "agree", wish, month="2027-01")
    report(a, x, "agree", wish, 409, "2027-01")
    assert report(action="export", month="2027-01")["items"][0]["label"].endswith("虚构踏青")
    with engine.begin() as conn:
        conn.execute(text("update couple_wish set done='2027-01-05'"))
    assert not report(action="preview", month="2027-01")["items"]
    (d,) = post(a, "photos/couple/list", x)["devices"]

    def photo(color):
        buf = io.BytesIO()
        Image.new("RGB", (10, 10), color).save(buf, "JPEG")
        raw = buf.getvalue()
        data = x | {
            "target": d["target"],
            "recipient": d["member"],
            "asset": str(uuid4()),
            "version": 0,
            "access": "preview",
            "digest": sha256(raw).hexdigest(),
            "data": base64.b64encode(raw).decode(),
            "relation": relation,
        }
        post(a, "photos/couple/change", data)
        with engine.begin() as conn:
            conn.execute(text("update couple_grants set shared_at='2026-12-31 15:59:59+00'"))
        return data

    red = photo("red")
    photo("blue")
    both = report()["items"]
    assert len(both) == 2
    row = next(i for i in both if red["asset"] in i["source"])
    report(a, x, "agree", row)
    report(b, y, "agree", row)
    assert len(report(action="preview")["items"]) == 1
    post(a, "photos/couple/change", red | {"access": "revoked", "version": 1, "data": ""})
    assert not report(b, y, "export")["items"]
    photo("red")
    assert len(report()["items"]) == 2
    assert not report(action="preview")["items"]
    report(b, y, "agree", row, 409)
    with engine.begin() as conn:
        conn.execute(
            text(
                "insert into child_origins(child_id,created_by,birth_date,transfer) select person_id,account_id,'1990-01-01',json_build_object('state','pending') from people where person_id=(select person_id from memberships where member_ref=:m)"
            ),
            {"m": y["member"]},
        )
    report(action="export", status=403)
    report(b, y, "preview", status=403)
    with engine.begin() as conn:
        conn.execute(text("update child_origins set transfer=json_build_object('state','done')"))
    assert len(report(b, y, month="2027-01")["items"]) == 1
    assert not report(b, y)["items"]
    stop = {"familyId": x["family"], "action": "stop", "rosterVersion": 1}
    post(a, "partnership", stop)
    report(b, y, "export", status=403)
    post(b, "partnership", stop | {"action": "end", "rosterVersion": 2})
    report(status=403)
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
            {"new": new_id, "old": relation},
        )
        conn.execute(
            text("update partnerships set invitation_id=:new where family_id=:f"),
            {"new": new_id, "f": x["family"]},
        )
    report(status=403)
    relation = str(new_id)
    assert not report()["items"]
    assert not report(month="2027-01")["items"]
