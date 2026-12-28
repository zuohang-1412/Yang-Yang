from uuid import UUID, uuid4

from sqlalchemy import text
from sqlalchemy.orm import Session

from yangyang.family.models import Family, Membership
from yangyang.identity.models import Person

from .support import bearer
from .test_child_registration import pair
from .test_child_roles import actor_id
from .test_new_home import register


def test_return_home(client, engine):
    me, partner, _ = pair(client, 9731)
    parent = register(client, 9733)
    with Session(engine) as db:
        old = Family(name="原家")
        db.add(old)
        db.flush()
        for user in (me, parent):
            person = db.query(Person).filter_by(account_id=actor_id(db, user)).one()
            if user is me:
                person_key = person.person_id.hex
            db.add(Membership(family_id=old.family_id, person_id=person.person_id))
        db.commit()

    def spaces(user):
        return [
            {"family": h["familyId"], "member": h["member"]}
            for h in client.get("/v1/spaces", headers=bearer(user)).json()["items"]
        ]

    def read(user, scope, code=200):
        r = client.post("/v1/home-view", headers=bearer(user), json=scope)
        assert r.status_code == code, r.text
        return r.json()

    new = spaces(partner)[0]
    here, there = sorted(spaces(me), key=lambda h: h["family"] == new["family"])
    assert here["member"] != there["member"]
    assert read(me, here)["owner"] == read(me, there)["owner"] == me["profile"]["yangyangId"]
    number = read(me, here)["profileNumber"]
    assert number == read(me, there)["profileNumber"]
    assert number.startswith("P") and person_key not in number.lower()
    assert str(UUID(person_key)) not in str(read(me, here)) and person_key not in str(
        read(me, there)
    )
    assert number not in str(read(parent, spaces(parent)[0]))
    assert number not in str(read(partner, new))
    for user, scope in [
        (parent, there),
        (partner, here),
        (me, here | {"member": there["member"]}),
        (me, new),
        (me, here | {"member": str(uuid4())}),
    ]:
        read(user, scope, 409)

    with engine.begin() as c:
        c.execute(
            text(
                "insert into child_origins(child_id,created_by,birth_date,transfer) select person_id,:p,date '2000-01-01',:t from people where account_id=:a"
            ),
            {"a": actor_id(c, me), "p": actor_id(c, parent), "t": '{"state":"done"}'},
        )
    data = share(client, parent, me, partner)
    assert read(me, here)["letters"] == [
        {"author": parent["profile"]["nickname"], "text": "七岁的夏天\n一起去看海"}
    ]
    assert read(me, there)["letters"] == []
    assert read(me, here)["expenses"] == read(parent, spaces(parent)[0])["expenses"] == []
    assert (
        read(me, there)["expenses"]
        == read(partner, new)["expenses"]
        == [{"label": "新家餐桌", "cents": 26850}]
    )
    assert read(partner, new)["photos"] == read(partner, new)["letters"] == []
    request = here | {"asset": data["upload"]["asset"], "version": 1, "kind": "original"}
    for user, scope in [(me, there), (partner, new), (parent, here)]:
        assert (
            client.post("/v1/photos/read", json=request | scope, headers=bearer(user)).status_code
            == 403
        )
    assert (
        client.post("/v1/photos/read", json=request, headers=bearer(me)).json()["data"]
        == data["upload"]["data"]
    )
    # Neither a different member nor a different family can reuse the invitation.
    for user, scope in [(me, there), (partner, new), (parent, spaces(parent)[0])]:
        forged = data["gift"] | {
            "action": "view",
            "family": scope["family"],
            "recipient": scope["member"],
        }
        assert client.post("/v1/gifts/invite", json=forged, headers=bearer(user)).status_code == 409
    assert client.post("/v1/photos/videos/list", json=here, headers=bearer(me)).status_code == 403
    stop = {"familyId": new["family"], "rosterVersion": 1, "action": "stop"}
    assert client.post("/v1/partnership", json=stop, headers=bearer(parent)).status_code == 404
    assert client.post("/v1/partnership", json=stop, headers=bearer(partner)).status_code == 200
    assert read(me, there)["expenses"] == read(partner, new)["expenses"] == []
    assert read(me, here)["photos"] and read(me, here)["letters"]
    withdraw(client, parent, data)
    assert read(me, here)["letters"] == read(me, here)["photos"] == []
    assert client.post("/v1/photos/read", json=request, headers=bearer(me)).status_code == 403


def share(client, parent, me, partner):
    import base64
    from hashlib import sha256
    from io import BytesIO

    from PIL import Image

    def call(user, path, body=None):
        url = "/v1/" + path
        r = (
            client.get(url, headers=bearer(user))
            if body is None
            else client.post(url, headers=bearer(user), json=body)
        )
        assert r.status_code == 200, (path, r.status_code, r.text[:120])
        return r.json()

    home = call(parent, "spaces")["items"][0]
    family = home["familyId"]
    dst = next(i["member"] for i in call(me, "spaces")["items"] if i["familyId"] == family)
    scope = {"family": family, "member": home["member"]}
    text = "七岁的夏天\n一起去看海"
    base = {"family": family, "recipient": dst, "digest": sha256(text.encode()).hexdigest()}
    item = call(
        parent, "gifts", base | {"action": "register", "kind": "家书", "occurred": "2025-05-01"}
    )
    item = call(
        parent,
        "gifts",
        base | {"action": "allow", "stamp": item["stamp"], "creator": item["creator"]},
    )
    gift = call(
        parent,
        "gifts/invite",
        {
            "action": "send",
            "family": family,
            "recipient": dst,
            "event": "成年",
            "entries": [{"digest": base["digest"], "stamp": item["stamp"], "value": text}],
        },
    )
    import json

    from .test_record_media import write

    assert all(d["member"] != dst for d in call(parent, "photos/media", scope)["devices"])
    board = call(parent, "photos/media", scope | {"photoTargets": True})
    target = next(d["target"] for d in board["devices"] if d["member"] == dst)
    out = BytesIO()
    Image.new("RGB", (64, 48), "coral").save(out, "PNG")
    raw = out.getvalue()
    upload = scope | {
        "asset": str(uuid4()),
        "target": target,
        "recipient": dst,
        "version": 0,
        "access": "original",
        "data": base64.b64encode(raw).decode(),
        "digest": sha256(raw).hexdigest(),
    }
    record = str(uuid4())
    owner = call(parent, "home-view", scope)["owner"]
    write(
        client,
        parent,
        record,
        json.dumps(
            {
                "author": owner,
                "title": "看海",
                "body": "本人保留",
                "occurredAt": "2025-05-01T12:00:00",
                "photo": upload["data"],
            }
        ),
    )
    request = {k: v for k, v in upload.items() if k not in ("version", "data")} | {
        "record": record,
        "video": False,
    }
    call(parent, "photos/share-record", request)
    sent = call(parent, "photos/media", scope)["items"][0]
    assert sent["asset"] == upload["asset"] and sent["record"] == record
    incoming = call(me, "photos/media", {"family": family, "member": dst})["items"][0]
    assert incoming["asset"] == upload["asset"] and incoming["record"] == ""

    assert call(parent, "photos/list", scope)["items"][0]["asset"] == upload["asset"]
    book = call(partner, "expenses")["books"][0]
    use = {"label": "新家餐桌", "cents": 26850}
    call(
        partner,
        "expenses",
        use
        | {
            "relation": book["relation"],
            "author": book["owner"],
            "operation": str(uuid4()),
            "ownPaid": 26850,
            "peerPaid": 0,
            "beneficiary": "both",
            "uses": [use],
        },
    )
    return {
        "upload": upload,
        "stop": scope | {"asset": upload["asset"], "kind": "photo", "version": 1},
        "gift": {"family": family, "recipient": dst, "ref": gift["ref"], "action": "withdraw"},
    }


def withdraw(client, parent, data):
    assert (
        client.post("/v1/photos/stop", headers=bearer(parent), json=data["stop"]).status_code == 204
    )
    assert (
        client.post("/v1/gifts/invite", headers=bearer(parent), json=data["gift"]).status_code
        == 200
    )
