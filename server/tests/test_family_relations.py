from uuid import uuid4

from sqlalchemy import text

from .support import bearer
from .test_child_registration import CREATE, context, form, pair
from .test_child_roles import roles
from .test_elder_invitations import draft, respond, send_elder
from .test_invitations import register
from .test_parent_invitations import decide, home, invitation, post, setup

GRAPH = "/v1/family-relations"
LABEL = "/v1/member-labels"


def graph(client, viewer, house, status=200):
    return post(client, viewer, GRAPH, {"familyId": house["familyId"]}, status)


def node(tree, name):
    (person,) = [p for p in tree["members"] if p["nickname"] == name]
    return person


def test_only_confirmed_edges_and_visible_members(client, engine):
    a, b, _ = setup(client, engine, 601)
    guest = register(client, 603)
    block = home(client, a)
    assert client.post(GRAPH, json={"familyId": block["familyId"]}).status_code == 401
    graph(client, guest, block, 404)
    elder = send_elder(client, a, draft(client, a, guest))
    current = graph(client, a, block)
    assert len(current["members"]) == 3
    assert len(current["links"]) == 2
    assert {r["kind"] for r in current["links"]} == {"partner", "mother"}
    assert guest["profile"]["nickname"] not in str(current)
    assert node(current, a["profile"]["nickname"])["isMe"]
    assert not node(current, b["profile"]["nickname"])["isMe"]
    assert node(current, "豆豆")["kind"] == "child"
    assert node(current, "豆豆")["memberRef"] == block["children"][0]["childRef"]
    decide(client, b, invitation(client, b), "father")
    respond(client, guest, elder)
    graph(client, guest, block, 404)
    now = graph(client, b, block)
    assert len(now["members"]) == 4 and len(now["links"]) == 4
    assert {l["kind"] for l in now["links"]} == {
        "partner",
        "mother",
        "father",
        "maternal_grandmother",
    }
    assert node(now, b["profile"]["nickname"])["isMe"]
    assert not node(now, a["profile"]["nickname"])["isMe"]
    assert now["rosterVersion"] == home(client, a)["rosterVersion"]
    assert not roles(client, b)
    assert not roles(client, guest)
    refs = {p["memberRef"] for p in now["members"]}
    for link in now["links"]:
        assert link["source"] in refs and link["target"] in refs
        if link["kind"] != "partner":
            assert link["source"] == node(now, "豆豆")["memberRef"]
    with engine.connect() as conn:
        for person in conn.scalars(
            text("SELECT person_id FROM memberships WHERE family_id=:id"), {"id": block["familyId"]}
        ):
            assert str(person) not in str(now)


def test_personal_labels_cannot_change_another_viewers_name_or_access(client, engine):
    a, b, _ = setup(client, engine, 604)
    decide(client, b, invitation(client, b), "father")
    elder = register(client, 606)
    respond(client, elder, send_elder(client, a, draft(client, a, elder)))
    house = home(client, a)
    before = graph(client, a, house)
    name = elder["profile"]["nickname"]
    ref = node(before, name)["memberRef"]
    body = context(house) | {"memberRef": ref, "label": " 外婆 "}
    for bad in (
        {"label": "x" * 25},
        {"label": "bad\nname"},
        {"viewerId": b["profile"]["yangyangId"]},
        {"role": "mother"},
    ):
        post(client, a, LABEL, body | bad, 422)
    post(client, elder, LABEL, body, 404)
    post(
        client,
        a,
        LABEL,
        body | {"memberRef": node(before, a["profile"]["nickname"])["memberRef"]},
        404,
    )
    post(client, a, LABEL, body | {"memberRef": str(uuid4())}, 404)
    post(client, a, LABEL, body | {"rosterVersion": 1}, 409)
    assert graph(client, a, house) == before
    for _ in range(2):
        result = post(client, a, LABEL, body)
        assert result["label"] == "外婆"
    after = graph(client, a, house)
    assert node(after, name) == node(before, name) | {"personalLabel": "外婆"}
    assert node(graph(client, b, house), name)["personalLabel"] == ""
    assert after["links"] == before["links"]
    assert home(client, a) == house
    assert not roles(client, elder)
    assert client.get("/v1/me", headers=bearer(elder)).json() == elder["profile"]
    post(client, a, LABEL, body | {"label": ""})
    assert graph(client, a, house) == before


def test_same_person_in_two_homes_has_separate_references_and_labels(client, engine):
    from .test_families import ACCEPT, families, send

    owner, _, first = pair(client, 607)
    partner = register(client, 609)
    elder = register(client, 610)
    second = post(client, partner, ACCEPT, send(client, owner, partner))
    for house in (first, second):
        post(client, owner, CREATE, form(client, engine, owner, house))
        current = next(h for h in families(client, owner) if h["familyId"] == house["familyId"])
        request = context(current) | {
            "childRef": current["children"][0]["childRef"],
            "role": "maternal_grandmother",
            "yangyangId": elder["profile"]["yangyangId"],
        }
        respond(client, elder, send_elder(client, owner, request))
    one, two = families(client, owner)
    name = elder["profile"]["nickname"]
    ref = node(graph(client, owner, one), name)["memberRef"]
    assert ref != node(graph(client, owner, two), name)["memberRef"]
    data = {"memberRef": ref, "label": "外婆"}
    post(client, owner, LABEL, data | context(two), 404)
    post(client, owner, LABEL, data | context(one))
    assert node(graph(client, owner, two), name)["personalLabel"] == ""
    assert node(graph(client, owner, one), name)["personalLabel"] == "外婆"


def test_stale_refs_cannot_reach_an_inactive_account_or_closed_family(client, engine):
    a, b, _ = setup(client, engine, 611)
    elder = register(client, 613)
    respond(client, elder, send_elder(client, a, draft(client, a, elder)))
    house = home(client, a)
    before = graph(client, a, house)
    ref = node(before, elder["profile"]["nickname"])["memberRef"]
    child = node(before, "豆豆")["memberRef"]

    def disable(account):
        with engine.begin() as conn:
            conn.execute(
                text("UPDATE accounts SET active=false WHERE public_id=:id"),
                {"id": account["profile"]["yangyangId"]},
            )

    disable(elder)
    assert len(graph(client, a, house)["members"]) == 3
    post(client, a, LABEL, context(house) | {"memberRef": ref, "label": "外婆"}, 404)
    disable(b)
    graph(client, a, house, 404)
    post(client, a, LABEL, context(house) | {"memberRef": child, "label": "豆豆"}, 404)
