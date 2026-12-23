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

    def kinds():
        return [e["kind"] for e in client.get("/v1/timeline", headers=bearer(b)).json()["items"]]

    assert kinds() == ["合影"]
    household = {"familyId": x["family"]}
    vote = household | {"relation": p["relation"], "revision": 0, "day": "2023-05-20"}
    original = board(b, y)
    assert post(a, "wedding/confirm", vote)["status"] == "waiting"
    assert post(b, "wedding/confirm", vote)["status"] == "confirmed"
    assert board(b, y) == original and kinds() == ["合影"]
    post(c, "wedding", household, 404)
    # A02: same couple, photo and personal labels throughout both turns.
    for user, label in [(a, "先生"), (b, "爱人")]:
        peer = post(user, "wedding", household)["partnerRef"]
        post(
            user,
            "member-labels",
            household | {"memberRef": peer, "rosterVersion": 1, "label": label},
        )
    snapshots = [post(user, "wedding", household) for user in (a, b)]
    assert [item["label"] for item in snapshots] == ["先生", "爱人"]
    request = {"todo": str(uuid4()), "recipient": snapshots[0]["partnerRef"], "title": "买菜"}
    (task,) = post(a, "assignments", request)["items"]
    receipt = {"requestId": task["requestId"], "revision": 0}
    accepted = post(b, "assignments/accept", receipt)
    assert accepted["items"][0]["todo"] == task["todo"]
    post(b, "assignments/complete", receipt | {"operatedMs": 1234})
    turns = post(b, "assignments/rotate", receipt)
    next_turn = next(r for r in turns["items"] if r["rotated"])
    post(a, "assignments/accept", {"requestId": next_turn["requestId"]})
    assert [post(user, "wedding", household) for user in (a, b)] == snapshots
    assert board(b, y) == original and kinds() == ["合影"]
    assert not client.get("/v1/assignments", headers=bearer(c)).json()["items"]
    for user in (a, b):
        result = client.get("/v1/assignments", headers=bearer(user)).json()
        assert len(result["items"]) == 2
        assert all(row["accepted"] for row in result["items"])
        assert "先生" not in str(result) and "爱人" not in str(result)
    post(a, change, p | {"access": "revoked", "version": 1, "data": ""})
    post(a, change, p, 409)
    post(a, change, retry, 409)
    assert not board(b, y)["items"]
    assert not kinds()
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
    assert kinds() == ["照片"]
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
    assert post(a, "wedding", household)["status"] == "empty"
    post(b, "wedding/confirm", vote, 409)
    assert not board(b, y)["items"]
    post(b, read, r, 403)
    post(a, change, p | {"asset": str(uuid4())}, 403)


def test_album_contacts_and_racing_close(client, engine):
    from .test_elder_invitations import KINDS, draft, register, respond, send_elder
    from .test_leave import end
    from .test_parent_invitations import post, setup

    a, b, _ = setup(client, engine, 9721, combined=False)
    strangers = [register(client, n) for n in range(9723, 9727)]
    for user, role in zip(strangers, KINDS, strict=True):
        respond(client, user, send_elder(client, a, draft(client, a, user, role)))

    def scope(user):
        h = client.get("/v1/spaces", headers=bearer(user)).json()["items"][0]
        return {"family": h["familyId"], "member": h["member"]}

    def review(user):
        return post(client, user, "/v1/photos/couple/list", scope(user))

    def board(user):
        return post(client, user, "/v1/photos/list", scope(user))

    x = scope(a)
    out = io.BytesIO()
    Image.new("RGB", (3, 3), "blue").save(out, "PNG")
    data = out.getvalue()

    def grant(user):
        return x | {
            "recipient": scope(user)["member"],
            "target": board(user)["here"],
            "asset": str(uuid4()),
            "version": 0,
            "access": "original",
            "digest": sha256(data).hexdigest(),
            "data": base64.b64encode(data).decode(),
        }

    url = "/v1/photos/change"
    assert not review(a)["ended"]
    first, second, third = map(grant, strangers[:3])
    for request in (first, second, third):
        post(client, a, url, request)
    post(client, a, url, third | {"version": 1, "access": "revoked", "data": ""})
    late = grant(b)
    with ThreadPoolExecutor(2) as pool:
        close = pool.submit(end, client, b)
        race = client.post(url, json=late, headers=bearer(a))
        close.result()
    assert race.status_code in (200, 403)
    post(client, a, url, late | {"asset": str(uuid4())}, 403)
    assert len(board(b)["items"]) == int(race.status_code == 200)
    assert review(a)["ended"]

    def counts(user):
        return {
            c["role"]: (c["sent"], c["received"], c["revoked"]) for c in review(user)["contacts"]
        }

    assert counts(a) == dict(zip(KINDS, [(1, 0, 0), (1, 0, 0), (0, 0, 1), (0, 0, 0)], strict=True))
    assert set(counts(b).values()) == {(0, 0, 0)}
    post(client, a, url, first | {"version": 1, "access": "revoked", "data": ""})
    post(client, a, url, first, 409)
    assert not board(strangers[0])["items"]
    read = {"asset": second["asset"], "kind": "original", "version": 1}
    for u in (strangers[0], b, strangers[3]):
        post(client, u, "/v1/photos/read", scope(u) | read, 403)
    assert (
        post(client, strangers[1], "/v1/photos/read", scope(strangers[1]) | read)["data"]
        == second["data"]
    )

    # Same elder, same display names, separate home and membership.
    elder = strangers[1]
    other, _, _ = setup(client, engine, 8575, combined=False)
    respond(client, elder, send_elder(client, other, draft(client, other, elder, KINDS[1])))
    homes = client.get("/v1/spaces", headers=bearer(elder)).json()["items"]
    assert len(homes) == 2 and homes[0]["name"] == homes[1]["name"]
    other_scope = scope(other)
    ref = next(h["member"] for h in homes if h["familyId"] == other_scope["family"])
    alt = {"family": other_scope["family"], "member": ref}
    post(client, elder, "/v1/photos/read", alt | read, 403)
    separate = second | other_scope | {"asset": str(uuid4()), "recipient": ref}
    post(client, other, url, separate)
    post(client, a, url, second | {"version": 1, "access": "revoked", "data": ""})
    assert (
        post(client, elder, "/v1/photos/read", alt | read | {"asset": separate["asset"]})["data"]
        == second["data"]
    )
    assert counts(a)[KINDS[1]] == (0, 0, 1)
    assert counts(other)[KINDS[1]] == (1, 0, 0)
