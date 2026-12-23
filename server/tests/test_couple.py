import base64
import io
from concurrent.futures import ThreadPoolExecutor
from hashlib import sha256
from uuid import uuid4

from PIL import Image
from sqlalchemy import text

from .support import bearer, credentials
from .test_child_registration import pair


def test_couple(client, engine):
    a, b, _ = pair(client, 2981)
    c, _, _ = pair(client, 2983)

    with engine.begin() as conn:
        conn.execute(
            text(
                "update people set nickname='同名家人' where nickname in ('家人2981','家人2982','家人2983','家人2984')"
            )
        )

    def scope(u):
        h = client.get("/v1/spaces", headers=bearer(u)).json()["items"][0]
        return {"family": h["familyId"], "member": h["member"]}

    x, y, z = map(scope, (a, b, c))

    def post(u, path, body, status=200):
        r = client.post("/v1/" + path, headers=bearer(u), json=body)
        assert r.status_code == status, r.text[:100]
        return r.json()

    def board(u, s):
        return post(u, "photos/couple/list", s)

    out = io.BytesIO()
    Image.new("RGB", (10, 10), "red").save(out, "JPEG", comment=b"private-location")
    raw = out.getvalue()

    def send(u, s):
        data = board(u, s)
        (d,) = data["devices"]
        return s | {
            "target": d["target"],
            "recipient": d["member"],
            "asset": str(uuid4()),
            "version": 0,
            "access": "preview",
            "digest": sha256(raw).hexdigest(),
            "data": base64.b64encode(raw).decode(),
            "relation": data["relation"],
        }

    change = "photos/couple/change"
    read = "photos/couple/read"
    p, q = send(a, x), send(b, y)
    post(a, change, p | {"relation": str(uuid4())}, 403)
    post(a, change, p | {"access": "original"}, 403)
    post(a, change, p | {"target": board(c, z)["here"]}, 403)
    # Repeat after loss of acknowledgement, including a new page with a new request ID.
    first = post(a, change, p)
    assert post(a, change, p) == first
    retry = p | {"asset": str(uuid4())}
    assert post(a, change, retry) == first
    assert post(a, change, retry) == first
    assert board(b, y)["items"] == [first]
    post(a, change, p | {"access": "revoked", "version": 1, "data": ""})
    post(a, change, p, 409)
    post(a, change, retry, 409)
    assert not board(b, y)["items"]
    p = send(a, x)
    post(a, change, p)
    post(a, change, retry, 409)
    post(b, change, q)
    r = y | {"asset": p["asset"], "version": 1, "kind": "preview"}
    assert b"private-location" not in base64.b64decode(post(b, read, r)["data"])
    post(c, read, r, 403)
    post(c, read, r | z, 403)
    post(b, read, r | {"kind": "original"}, 403)
    post(b, "photos/read", r, 403)
    assert not post(b, "photos/list", y)["items"]
    other = client.post("/v1/sessions", json=credentials(2982) | {"device": "android"}).json()
    post(other, read, r, 403)
    with engine.begin() as conn:
        conn.execute(
            text(
                "update device_sessions set trusted=true where scope_id=(select scope_id from device_sessions where account_id=(select account_id from device_sessions where scope_id=:target) and scope_id<>:target limit 1)"
            ),
            {"target": p["target"]},
        )
    post(other, read, r, 403)
    assert not [i for i in board(other, y)["items"] if i["sender"] == x["member"]]
    independent = {k: v for k, v in p.items() if k != "relation"} | {"asset": str(uuid4())}
    post(a, "photos/change", independent)
    stop = {"familyId": x["family"], "action": "stop", "rosterVersion": 1}
    with ThreadPoolExecutor(2) as pool:
        future = pool.submit(post, a, "partnership", stop)
        response = client.post("/v1/" + change, headers=bearer(a), json=p | {"asset": str(uuid4())})
        assert response.status_code in (200, 403)
        future.result()
    post(b, read, r, 403)
    assert len(board(a, x)["items"]) == 1
    post(a, change, p, 403)
    post(b, "partnership", stop | {"action": "end", "rosterVersion": 2})
    post(a, read, r | x | {"asset": q["asset"]}, 403)
    assert board(a, x)["items"] == board(b, y)["items"] == []
    post(b, "photos/read", r | {"asset": independent["asset"]})
    with engine.begin() as conn:
        conn.execute(
            text(
                "update partnerships set ended_at=null,first_stopped=null,second_stopped=null where family_id=:f"
            ),
            {"f": x["family"]},
        )
    assert not board(a, x)["items"]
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
    assert board(a, x)["relation"] == str(new_id)
    assert not board(b, y)["items"]
    post(b, read, r, 403)
    post(a, change, p | {"asset": str(uuid4())}, 403)
