import base64
from hashlib import sha256
from io import BytesIO
from uuid import uuid4

import pytest
from PIL import Image
from sqlalchemy import text

from .support import bearer, credentials
from .test_child_roles import actor_id
from .test_families import ACCEPT, families, send
from .test_invitations import INVITES, invitation


def register(client, n):
    body = credentials(n) | {"phone": f"1390294{n:04d}", "nickname": f"家人{n}"}
    reply = client.post("/v1/registrations", json=body)
    assert reply.status_code == 200
    return reply.json()


@pytest.mark.parametrize("sender", [True, False])
def test_new_home_rechecks_both_profiles(client, engine, sender):
    kid, peer, parent = [register(client, n + 3 * int(sender)) for n in (9411, 9412, 9413)]
    a, b = (kid, peer) if sender else (peer, kid)

    def face(user, action, code="", expected=""):
        return client.post(
            "/v1/face-code",
            headers=bearer(user),
            json={
                "action": action,
                "relation": "partner_new_home",
                "code": code,
                "expected": expected,
            },
        )

    code = face(a, "pair").json()["code"]
    assert face(b, "claim", code).status_code == 200
    body = send(client, a, b)
    with engine.begin() as c:
        c.execute(
            text(
                "insert into child_origins(child_id,created_by,birth_date,transfer) "
                "select person_id,:parent,current_date-interval '17 years',:state "
                "from people where account_id=:kid"
            ),
            {"parent": actor_id(c, parent), "kid": actor_id(c, kid), "state": '{"state":"done"}'},
        )
    assert client.post(ACCEPT, json=body, headers=bearer(b)).status_code == 409
    assert families(client, peer) == []
    assert client.post(INVITES, json=invitation(b), headers=bearer(a)).status_code == 409
    assert face(kid, "issue").status_code == 409
    assert face(kid, "pair").status_code == 409
    assert face(kid, "claim", face(peer, "issue").json()["code"]).status_code == 409
    assert face(a, "send", code, b["profile"]["yangyangId"]).status_code == 409
    assert face(a, "cancel", code).status_code == 200
    assert client.post(INVITES + "/withdraw", json=body, headers=bearer(a)).status_code == 200


def test_accepted_invitation_cannot_restore_departed_member(client):
    from .test_admin import change
    from .test_leave import end, preview

    a, b = [register(client, n) for n in (9421, 9422)]
    body = send(client, a, b)

    def accept():
        return client.post(ACCEPT, json=body, headers=bearer(b))

    home = accept().json()
    assert accept().json() == home
    end(client, b)
    assert accept().status_code == 409
    change(client, b, "leave", preview(client, b)["target"])
    replay = accept()
    assert replay.status_code == 409
    assert home["familyId"] not in replay.text
    assert not families(client, b)
    assert len(families(client, a)[0]["members"]) == 1


def test_managed_adult_can_decline_but_cannot_start_home(client, engine):
    kid, peer, parent = [register(client, n) for n in (9431, 9432, 9433)]
    body = send(client, peer, kid)
    with engine.begin() as c:
        params = {"kid": actor_id(c, kid), "parent": actor_id(c, parent)}
        c.execute(
            text(
                "insert into child_origins(child_id,created_by,birth_date) "
                "select person_id,:parent,current_date-interval '18 years' "
                "from people where account_id=:kid"
            ),
            params,
        )
        c.execute(
            text(
                "insert into child_managers(child_id,account_id,role) "
                "select person_id,:parent,'primary' from people where account_id=:kid"
            ),
            params,
        )
    assert client.post(ACCEPT, json=body, headers=bearer(kid)).status_code == 409
    assert client.post(INVITES + "/decline", json=body, headers=bearer(kid)).status_code == 200
    assert client.post(INVITES, json=invitation(peer), headers=bearer(kid)).status_code == 409


@pytest.mark.parametrize("refuse", [False, True])
def test_two_homes_keep_identity_members_and_old_photo_separate(client, engine, refuse):
    start = 9510 if refuse else 9500
    mom, dad, kid, peer, *elders = [register(client, n) for n in range(start, start + 8)]
    old = client.post(ACCEPT, json=send(client, mom, dad), headers=bearer(dad)).json()["familyId"]
    with engine.begin() as c:
        for user in [kid, *elders]:
            c.execute(
                text(
                    "insert into memberships(family_id,person_id,manages_roster) select :fid,person_id,false from people where account_id=:a"
                ),
                {"fid": old, "a": actor_id(c, user)},
            )
        who = actor_id(c, kid)
        pid = c.scalar(text("select person_id from people where account_id=:a"), {"a": who})
        c.execute(
            text(
                "insert into child_origins(child_id,created_by,birth_date,transfer) values(:p,:a,current_date-interval '18 years',:t)"
            ),
            {"p": pid, "a": actor_id(c, mom), "t": '{"state":"done"}'},
        )

    def spaces(user):
        return {
            r["familyId"]: r["member"]
            for r in client.get("/v1/spaces", headers=bearer(user)).json()["items"]
        }

    def photo(user, action, scope, status=200):
        res = client.post("/v1/photos/" + action, json=scope, headers=bearer(user))
        assert res.status_code == status
        return res.json()

    original = spaces(kid)
    src = {"family": old, "member": spaces(mom)[old]}
    dst = {"family": old, "member": spaces(dad)[old]}
    out = BytesIO()
    Image.new("RGB", (3, 3), "blue").save(out, "PNG")
    raw = out.getvalue()
    asset = str(uuid4())
    photo(
        mom,
        "change",
        src
        | {
            "asset": asset,
            "recipient": dst["member"],
            "target": photo(dad, "list", dst)["here"],
            "version": 0,
            "access": "original",
            "data": base64.b64encode(raw).decode(),
            "digest": sha256(raw).hexdigest(),
        },
    )
    request = dst | {"asset": asset, "version": 1, "kind": "original"}
    if refuse:
        target = {"family": old, "recipient": original[old]}

        def gift(user, path, **payload):
            response = client.post("/v1/gifts" + path, headers=bearer(user), json=target | payload)
            assert response.status_code == 200
            return response.json()

        entries = []
        for kind, data in [("家书", "愿你自在成长".encode()), ("影像", raw)]:
            digest = sha256(data).hexdigest()
            row = gift(mom, "", action="register", digest=digest, occurred="2025-04-01", kind=kind)
            consent = gift(
                mom, "", action="allow", digest=digest, creator=row["creator"], stamp=row["stamp"]
            )
            entries.append(
                {
                    "digest": digest,
                    "stamp": consent["stamp"],
                    "value": data.decode() if kind == "家书" else base64.b64encode(data).decode(),
                }
            )
        gift_ref = gift(
            mom, "/invite", action="send", entries=entries, event="毕业", requestId=str(uuid4())
        )["ref"]
        gift(kid, "/invite", action="decline", ref=gift_ref)
    body = send(client, kid, peer)
    assert not spaces(peer) and spaces(kid) == original
    photo(peer, "read", request, 403)
    home = client.post(ACCEPT, json=body, headers=bearer(peer)).json()
    new = home["familyId"]
    assert len(home["members"]) == 2 and not home["children"]
    assert set(spaces(peer)) == {new} and set(spaces(mom)) == {old}
    if refuse:
        board = client.get("/v1/gifts", headers=bearer(peer))
        assert board.status_code == 200 and gift_ref not in board.text and old not in board.text
        assert not client.post(
            "/v1/museum", headers=bearer(peer), json={"family": new, "action": "list"}
        ).json()["items"]
    assert spaces(kid) == original | {new: spaces(kid)[new]}
    photo(peer, "read", request, 403)
    photo(peer, "read", request | {"family": new, "member": spaces(peer)[new]}, 403)
    photo(mom, "list", {"family": new, "member": spaces(kid)[new]}, 403)
    assert base64.b64decode(photo(dad, "read", request)["data"]) == raw
    with engine.connect() as c:
        for fid, size in [(old, 7), (new, 2)]:
            assert (
                c.scalar(text("select count(*) from memberships where family_id=:f"), {"f": fid})
                == size
            )
            assert (
                c.scalar(
                    text(
                        "select count(*) from memberships join people using(person_id) where family_id=:f and person_id=:p and account_id=:a"
                    ),
                    {"f": fid, "p": pid, "a": who},
                )
                == 1
            )
    from .test_admin import change
    from .test_leave import end

    def blocks():
        return {
            item["familyId"]: item["block"]
            for item in client.get("/v1/departures", headers=bearer(kid)).json()["items"]
        }

    assert blocks()[old] and blocks()[new]
    end(client, kid)
    assert blocks()[old] and not blocks()[new]
    change(client, kid, "leave", spaces(kid)[new])
    assert spaces(kid) == original
    assert client.post(ACCEPT, json=body, headers=bearer(peer)).status_code == 409
    assert spaces(kid) == original
