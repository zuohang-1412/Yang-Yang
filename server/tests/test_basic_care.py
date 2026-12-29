from uuid import uuid4

from .test_care_grants import GRANTS, bootstrap, request_for
from .test_elder_invitations import draft, respond, send_elder
from .test_invitations import register
from .test_parent_invitations import decide, home, invitation, post, setup

BOARD = "/v1/basic-care"
SWITCH = BOARD + "/switch"
SAVE = BOARD + "/entries"


def parent(client, owner):
    h = home(client, owner)
    return {"familyId": h["familyId"], "ref": h["children"][0]["childRef"], "elder": False}


def elder(scope, link):
    return scope | {"ref": link["relationId"], "elder": True}


def entry(scope, kind="bowel"):
    return scope | {
        "action": "add",
        "category": kind,
        "note": "午后" if kind != "sleep" else "",
        "quantity": 30 if kind != "bowel" else 0,
        "unit": {"bowel": "", "sleep": "分钟", "food": "毫升"}[kind],
        "requestId": str(uuid4()),
        "recordId": "",
        "version": "",
        "revision": 0,
    }


def test_both_parents_control_only_confirmed_links(client, engine):
    a, b, _ = setup(client, engine, 881)
    c = register(client, 883)
    invite = send_elder(client, a, draft(client, a, c))
    scope = parent(client, a)
    assert not post(client, a, BOARD, scope)["links"]
    post(client, b, BOARD, scope, 404)
    post(client, c, BOARD, scope | {"ref": invite["invitationId"], "elder": True}, 404)
    decide(client, b, invitation(client, a), "father")
    respond(client, c, invite)
    [link] = post(client, b, BOARD, scope)["links"]
    target = elder(scope, link)
    assert post(client, c, BOARD, target)["enabled"]
    post(client, b, BOARD, target, 404)
    off = scope | {"relationId": link["relationId"], "enabled": False, "revision": 0}
    post(client, c, SWITCH, off, 404)
    assert not post(client, b, SWITCH, off)["links"][0]["enabled"]
    post(client, a, SWITCH, off, 409)
    disabled = post(client, c, BOARD, target)
    assert not disabled["enabled"] and not disabled["items"]
    post(client, c, SAVE, entry(target), 403)
    post(client, a, GRANTS, request_for(client, a, c), 404)
    post(client, a, SWITCH, off | {"enabled": True, "revision": 1})
    post(client, c, SAVE, entry(target), 409)
    assert post(client, c, SAVE, entry(target) | {"revision": 2})["items"]


def test_shared_records_author_and_isolation(client, engine):
    a, partner, c = bootstrap(client, engine, 885)
    scope = parent(client, a)
    [link] = post(client, a, BOARD, scope)["links"]
    target = elder(scope, link)
    for bad in [partner, register(client, 888)]:
        post(client, bad, BOARD, target, 404)
        post(client, bad, SAVE, entry(target), 404)
    post(client, c, BOARD, target | {"familyId": str(uuid4())}, 404)
    post(client, c, SAVE, entry(target) | {"author": "妈妈"}, 422)
    post(client, c, SAVE, entry(target) | {"category": "medication"}, 422)
    for kind in ["food", "sleep", "bowel"]:
        body = entry(target, kind)
        saved = post(client, c, SAVE, body)
        assert post(client, c, SAVE, body) == saved
        [item] = saved["items"]
        assert item["author"] == c["profile"]["nickname"] and item["mine"]
        [other] = post(client, a, BOARD, scope)["items"]
        assert not other["mine"] and other["id"] == item["id"]
        edit = body | {"action": "edit", "recordId": item["id"], "version": item["version"]}
        post(client, a, SAVE, edit | scope, 403)
        post(client, a, SAVE, edit | scope | {"action": "delete"}, 403)
        edit.update({"note": "睡醒"} if kind == "bowel" else {"quantity": 20})
        [changed] = post(client, c, SAVE, edit)["items"]
        assert changed["version"] != item["version"]
        post(client, c, SAVE, edit, 409)
        post(client, c, SAVE, edit | {"action": "delete", "version": changed["version"]})
        assert not post(client, a, BOARD, scope)["items"]


def test_switch_is_independent_per_child_and_elder(client, engine):
    from .test_care_grants import answer, items
    from .test_child_registration import CREATE, form

    a, _, c = bootstrap(client, engine, 889)
    second = register(client, 892)
    respond(client, second, send_elder(client, a, draft(client, a, second, "maternal_grandfather")))
    post(client, a, CREATE, form(client, engine, a, home(client, a)) | {"nickname": "暖暖"})
    scope = parent(client, a)
    fam = home(client, a)
    index = next(i for i, x in enumerate(fam["children"]) if x["nickname"] == "暖暖")
    other = scope | {"ref": fam["children"][index]["childRef"]}
    scope["ref"] = fam["children"][1 - index]["childRef"]
    respond(client, c, send_elder(client, a, draft(client, a, c, index=index)))
    links = post(client, a, BOARD, scope)["links"]
    first = next(x for x in links if x["name"] == c["profile"]["nickname"])
    grandpa = next(x for x in links if x != first)
    [sibling] = post(client, a, BOARD, other)["links"]
    legacy = post(client, a, GRANTS, request_for(client, a, c))
    answer(client, c, legacy)
    post(client, c, SAVE, entry(elder(scope, first)))
    assert not post(client, c, BOARD, elder(other, sibling))["items"]
    off = scope | {"relationId": first["relationId"], "revision": 0, "enabled": False}
    post(client, a, SWITCH, off | other, 404)
    post(client, a, SWITCH, off)
    assert not post(client, c, BOARD, elder(scope, first))["enabled"]
    assert post(client, c, BOARD, elder(other, sibling))["enabled"]
    assert post(client, second, BOARD, elder(scope, grandpa))["enabled"]
    assert len(post(client, a, BOARD, scope)["items"]) == 1
    assert not any(g["status"] in ("pending", "accepted") for g in items(client, c))
