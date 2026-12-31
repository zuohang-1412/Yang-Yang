import base64
from io import BytesIO
from uuid import uuid4

import pytest
from PIL import Image

from .conftest import isolated_database
from .test_care_grants import bootstrap, items, request_for
from .test_parent_invitations import post

URL = "/v1/family-groups"


@pytest.fixture(scope="module")
def engine():
    with isolated_database() as db:
        yield db


def test_group_history_and_independent_reader(client, engine, accepted):
    owner, partner, elder = bootstrap(client, engine, 8831)
    _, _, outsider = bootstrap(client, engine, 8841)
    scope = request_for(client, owner, elder)
    child = items(client, owner, "/v1/managed-children")[0]
    photo = BytesIO()
    Image.new("RGB", (60, 40), "green").save(photo, "PNG")
    work = {k: scope[k] for k in ("requestId", "familyId", "childRef")}
    work.update(
        authorizationRef=child["authorizationRef"],
        created="2026-01-01",
        words="小树",
        original=base64.b64encode(photo.getvalue()).decode(),
        remove=False,
    )
    art = post(client, owner, "/v1/artwork", work)["items"][0]
    post(
        client,
        owner,
        "/v1/artwork",
        dict(work, original="", action="share", recipientRef=art["readers"][0]["ref"], revision=0),
    )

    def board(user):
        return post(client, user, URL, {"family": scope["familyId"]})

    def change(group, action, status=200, **extra):
        return post(
            client,
            owner,
            URL,
            dict(
                family=scope["familyId"],
                action=action,
                side=group["side"],
                revision=group["revision"],
                **extra,
            ),
            status,
        )

    accepted["staffing"] = False
    accepted["identity"] = False
    token = board(owner)["stopToken"]
    accepted["identity"] = True
    first, second = board(owner)["groups"]
    reader = board(owner)["sources"][0]["candidates"][0]["ref"]
    change(first, "join", reader=str(uuid4()), status=403)
    change(first, "join", reader=reader)
    change(first, "join", reader=reader, status=409)
    assert not board(elder)["received"]
    source = board(owner)["sources"][0]
    share = {"source": source["ref"], "album": "孩子作品", "reader": reader}
    change(board(owner)["groups"][0], "publish", **share)
    accepted["identity"] = False
    post(
        client,
        owner,
        URL,
        {"family": scope["familyId"], "action": "stop_sharing", "stopToken": token},
        409,
    )
    accepted["identity"] = True
    received = board(elder)["received"][0]
    read = {"family": scope["familyId"], "ticket": received["ticket"]}
    assert post(client, elder, URL + "/image", read)["image"]
    from .test_basic_care import BOARD, SAVE, SWITCH, entry, parent
    from .test_basic_care import elder as care_target

    # Group access and care must never grant each other.
    child_scope = parent(client, owner)
    [relation] = post(client, owner, BOARD, child_scope)["links"]
    switch = child_scope | {"relationId": relation["relationId"], "enabled": False, "revision": 0}
    post(client, owner, SWITCH, switch)
    from .test_elder_web import check_care_boundary

    params = check_care_boundary(client, owner, elder, read, reader)
    post(client, elder, SAVE, entry(care_target(child_scope, relation)), 403)
    assert post(client, elder, URL + "/image", read)["image"]
    post(client, owner, SWITCH, switch | {"enabled": True, "revision": 1})
    for user in partner, outsider:
        post(client, user, URL + "/image", read, 403)
    change(second, "join", reader=reader)
    assert len(board(elder)["received"]) == 1
    change(board(owner)["groups"][1], "publish", **share)
    change(board(owner)["groups"][0], "remove", reader=reader)
    assert client.post("/elder/access", json=params).status_code == 403
    change(board(owner)["groups"][0], "join", reader=reader)
    assert len(board(elder)["received"]) == 1
    change(board(owner)["groups"][1], "remove", reader=reader)
    assert not board(elder)["received"]
    post(client, elder, URL + "/image", read, 403)
    from .support import bearer

    assert client.get("/v1/artwork", headers=bearer(elder)).json()["received"]


def test_photo_snapshot(client, engine, accepted):
    import json

    from sqlalchemy import text

    from .support import bearer
    from .test_child_registration import pair
    from .test_child_roles import actor_id
    from .test_invitations import register

    owner, partner, home = pair(client, 8851)
    elder, other = register(client, 8853), register(client, 8854)
    family = home["familyId"]
    # Adult handover and both parents are fixtures, no child or care grant is created.
    with engine.begin() as conn:
        for child, parent in [(owner, elder), (partner, other)]:
            args = {
                "family": family,
                "child": actor_id(conn, child),
                "parent": actor_id(conn, parent),
            }
            conn.execute(
                text(
                    "insert into memberships(family_id,person_id,manages_roster) select :family,person_id,false from people where account_id=:parent"
                ),
                args,
            )
            conn.execute(
                text(
                    "insert into child_origins(child_id,created_by,birth_date,transfer) select person_id,:parent,current_date-interval '24 years',:done from people where account_id=:child"
                ),
                dict(args, done='{"state":"done"}'),
            )
            conn.execute(
                text(
                    "insert into parent_links(family_id,child_id,parent_id,role) select :family,c.person_id,p.person_id,'mother' from people c,people p where c.account_id=:child and p.account_id=:parent"
                ),
                args,
            )
    photo = BytesIO()
    Image.new("RGB", (80, 40), "red").save(photo, "PNG")
    row = {
        "author": owner["profile"]["yangyangId"],
        "kind": "时光日记",
        "subject": "自己",
        "body": "不分享正文",
        "photo": base64.b64encode(photo.getvalue()).decode(),
        "time": "2026-02-01",
    }
    key = str(uuid4())

    def write(version):
        result = client.put(
            "/v1/me/records",
            headers=bearer(owner),
            json={
                "importing": False,
                "items": [
                    {"kind": "diary", "record": key, "version": version, "payload": json.dumps(row)}
                ],
            },
        )
        assert result.status_code == 200

    write(0)

    def act(user=owner, status=200, **extra):
        return post(client, user, URL, dict(family=family, **extra), status)

    board = act()

    def relative(person):
        return next(
            p["ref"] for p in board["people"] if person["profile"]["yangyangId"] in p["name"]
        )

    reader = relative(elder)
    act(action="join", side="伴侣的父母", reader=relative(other))
    source = board["sources"][0]["ref"]
    change = {"side": "我的父母", "reader": reader}
    act(action="join", **change)
    for version, album in enumerate(("宝宝", "婚礼", "旅行"), 1):
        act(action="publish", revision=version, source=source, album=album, **change)
    assert not act(other)["received"]
    act(
        action="publish",
        revision=1,
        side="伴侣的父母",
        reader=relative(other),
        source=source,
        album="婚礼",
    )
    assert len(act(other)["received"]) == 1
    with engine.begin() as conn:
        conn.execute(
            text(
                "update parent_links set confirmed_at=clock_timestamp() where family_id=:family and parent_id=(select person_id from people where account_id=:parent)"
            ),
            {"family": family, "parent": actor_id(conn, other)},
        )
    assert not act(other)["received"]
    result = act(elder)
    assert len(result["received"]) == 3 and "不分享正文" not in str(result)
    read = {"family": family, "ticket": result["received"][0]["ticket"]}
    post(client, elder, URL + "/image", read)
    from .test_elder_web import check_access

    visit = check_access(client, owner, family, reader, result["received"], engine)
    accepted["export"] = False
    post(client, elder, URL + "/image", read, 403)
    for action in ("view", "check", "download", "forward", "comment"):
        assert client.post("/elder/access", json=visit | {"action": action}).status_code == 403
    act(status=403, action="publish", revision=4, source=source, album="宝宝", **change)
    restricted = act(elder)
    assert restricted.pop("stopToken") and not any(restricted.values())
    old_token = act()["stopToken"]
    assert not any(act(action="withdraw", revision=4, ticket=read["ticket"], **change).values())
    act(status=409, action="stop_sharing", stopToken=old_token)
    accepted["export"] = True
    post(client, elder, URL + "/image", read, 403)
    assert client.post("/elder/access", json=visit).status_code == 200
    assert client.post("/elder/access", json=visit | {"index": 0}).status_code == 403
    remaining = act(elder)["received"]
    assert len(remaining) == 2
    read["ticket"] = remaining[0]["ticket"]
    row["trashedAt"] = "2026-02-02"
    write(1)
    assert client.post("/elder/access", json=visit).status_code == 403
    assert not act(elder)["received"]
    post(client, elder, URL + "/image", read, 403)
    act(status=403, action="publish", revision=5, source=source, album="宝宝", **change)
    row.pop("trashedAt")
    write(2)
    assert client.post("/elder/access", json=visit).status_code == 403
    assert not act(elder)["received"]
    post(client, elder, URL + "/image", read, 403)
    accepted["identity"] = False
    token = act()["stopToken"]
    assert not any(act(action="stop_sharing", stopToken=token).values())
    accepted["identity"] = True
    assert not any(group["people"] for group in act()["groups"])
