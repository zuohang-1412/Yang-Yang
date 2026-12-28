import base64
import struct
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


def test_notes(client, engine, monkeypatch):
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
    key = str(uuid4())

    def act(user=a, home=x, action="list", status=200, ref=key, **kw):
        return post(
            user, "questions/notes", dict(**home, action=action, relation=r, ref=ref, **kw), status
        )

    def send(_):
        return act(action="send", kind="text", value="虚构的星光")

    with ThreadPoolExecutor(2) as pool:
        assert all(len(v["items"]) == 1 for v in pool.map(send, range(2)))
    act(c, z, status=403)
    act(b, y, "withdraw", 403)
    act(b, y, "send", ref=str(uuid4()), reply=key, kind="emoji", value="🌙")
    with engine.connect() as conn:
        assert "虚构的星光".encode() not in conn.scalar(text("select sealed from couple_note"))
    act(action="withdraw")
    act(action="withdraw")
    assert "虚构的星光" not in str(act(b, y))
    act(action="send", kind="text", value="虚构的星光", status=409)

    voice = str(uuid4())
    raw = (
        struct.pack(
            "<4sI8sIHHIIHH4sI",
            b"RIFF",
            3236,
            b"WAVEfmt ",
            16,
            1,
            1,
            16000,
            32000,
            2,
            16,
            b"data",
            3200,
        )
        + b"\x01\x00" * 1600
    )
    encoded = base64.b64encode(raw).decode()
    for _ in range(2):
        assert encoded not in str(act(action="send", ref=voice, kind="voice", value=encoded))
    assert act(b, y, "play", ref=voice)["audio"] == encoded
    act(c, z, "play", 403, ref=voice)
    act(b, x, "play", 403, ref=voice)
    untrusted = client.post("/v1/sessions", json=credentials(8210) | {"device": "android"}).json()
    act(untrusted, x, "play", 403, ref=voice)
    with engine.begin() as conn:
        sealed, blob = conn.execute(
            text("select sealed,voice from couple_note where ref=:ref"), {"ref": voice}
        ).one()
        assert len(sealed) < 100 and encoded.encode() not in blob
        assert "虚构的星光" not in str(conn.execute(text("select * from question_access")).all())
        conn.execute(
            text(
                "insert into child_origins(child_id,created_by,birth_date,transfer) select person_id,account_id,'1990-01-01',json_build_object('state','pending') from people where person_id=(select person_id from memberships where member_ref=:m)"
            ),
            {"m": y["member"]},
        )
    act(action="play", ref=voice, status=403)
    with engine.begin() as conn:
        conn.execute(text("update child_origins set transfer=json_build_object('state','done')"))
    act(action="play", ref=voice)
    act(action="withdraw", ref=voice)
    act(b, y, "play", 403, ref=voice)
    with engine.connect() as conn:
        assert (
            conn.scalar(text("select voice from couple_note where ref=:ref"), {"ref": voice})
            is None
        )
    stop = {"familyId": x["family"], "action": "stop", "rosterVersion": 1}
    post(a, "partnership", stop)
    act(b, y, status=403)
    post(b, "partnership", stop | {"action": "end", "rosterVersion": 2})
    act(status=403)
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

    act(action="send", ref=str(uuid4()), kind="text", value="迟到", status=403)
    assert not post(a, "questions/notes", dict(**x, relation=str(new_id), action="list", ref=key))[
        "items"
    ]
