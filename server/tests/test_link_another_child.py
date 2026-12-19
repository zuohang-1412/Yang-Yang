from concurrent.futures import ThreadPoolExecutor
from uuid import uuid4

from sqlalchemy import text

from .test_care_grants import GRANTS, OPTIONS, SAMPLE, VIEW, answer, bootstrap, items, request_for
from .test_child_registration import CREATE, context, form
from .test_elder_families import joined
from .test_elder_invitations import counts, draft, respond, send_elder
from .test_invitations import register
from .test_parent_invitations import home, post, setup


def test_existing_elder_confirms_one_more_relationship_not_one_more_person(client, engine):
    a, b, gran = bootstrap(client, engine, 921)
    stranger = register(client, 924)
    original = home(client, a)
    (old,) = original["children"][0]["linkedElders"]
    assert old["profile"] == gran["profile"] and old["role"] == "maternal_grandmother"
    assert old["invitationTail"] == joined(client, gran)[0]["ties"][0]["invitationTail"]
    post(client, a, CREATE, form(client, engine, a, original) | {"nickname": "小宝"})
    before = home(client, a)
    assert before["children"][1]["linkedElders"] == []
    assert counts(engine, before) == (5, 3, 2)
    first = send_elder(client, a, draft(client, a, gran, index=1))
    assert joined(client, gran)[0]["ties"][0]["childName"] == "豆豆"
    assert len(joined(client, gran)[0]["ties"]) == 1
    respond(client, stranger, first, status=404)
    respond(client, gran, first, "decline")
    assert before == home(client, a)
    again = send_elder(client, a, draft(client, a, gran, index=1))
    with ThreadPoolExecutor(max_workers=3) as pool:
        accepted = list(pool.map(lambda _: respond(client, gran, again), range(3)))
    assert all(item["status"] == "accepted" for item in accepted)
    assert counts(engine, before) == (5, 3, 2)
    after = home(client, b)
    assert after["children"][0]["linkedElders"] == [old]
    (added,) = after["children"][1]["linkedElders"]
    assert added["profile"] == gran["profile"]
    assert added["invitationTail"] == again["invitationId"][-6:].upper()
    assert after["rosterVersion"] == before["rosterVersion"] + 1
    assert {i["childName"] for i in joined(client, gran)[0]["ties"]} == {"豆豆", "小宝"}
    assert not joined(client, stranger)
    send_elder(client, a, draft(client, a, gran, index=1), 409)


def test_identical_names_cross_check_invitation_and_isolate_care_by_subject(client, engine):
    owner, _, gran = bootstrap(client, engine, 925)
    original = home(client, owner)
    one = request_for(client, owner, gran)
    grant = post(client, owner, GRANTS, one)
    answer(client, gran, grant)
    first_scope = {"grantId": grant["grantId"], "category": "sleep"}
    post(client, gran, SAMPLE, first_scope | {"requestId": str(uuid4())})
    post(client, owner, CREATE, form(client, engine, owner, original))
    other = home(client, owner)["children"][1]
    assert len(items(client, owner, OPTIONS)) == 1
    post(
        client,
        owner,
        GRANTS,
        one
        | context(home(client, owner))
        | {"requestId": str(uuid4()), "childRef": other["childRef"]},
        404,
    )
    second = send_elder(client, owner, draft(client, owner, gran, index=1))
    respond(client, gran, second)
    options = items(client, owner, OPTIONS)
    current = home(client, owner)
    assert [item["childNumber"] for item in options] == [1, 2]
    for index, kid in enumerate(current["children"]):
        (chosen,) = [o for o in options if o["childRef"] == kid["childRef"]]
        assert chosen["childNumber"] == index + 1
        assert chosen["childName"] == "豆豆"
    links = joined(client, gran)[0]["ties"]
    assert {t["invitationTail"] for t in links} == {
        kid["linkedElders"][0]["invitationTail"] for kid in current["children"]
    }
    assert all("childRef" not in item and "familyId" not in item for item in links)
    (active,) = items(client, gran)
    assert active["invitationTail"] == current["children"][0]["linkedElders"][0]["invitationTail"]
    assert active["invitationTail"] != second["invitationId"][-6:].upper()
    post(
        client,
        gran,
        SAMPLE,
        first_scope | {"requestId": str(uuid4()), "childRef": other["childRef"]},
        422,
    )
    new = post(
        client,
        owner,
        GRANTS,
        one | context(current) | {"requestId": str(uuid4()), "childRef": other["childRef"]},
    )
    assert (
        new["status"] == "pending" and new["invitationTail"] == second["invitationId"][-6:].upper()
    )
    other_scope = first_scope | {"grantId": new["grantId"]}
    post(client, gran, VIEW, other_scope, 409)
    answer(client, gran, new)
    assert not post(client, gran, VIEW, other_scope)["samples"]
    assert len(post(client, gran, VIEW, first_scope)["samples"]) == 1
    with engine.connect() as c:
        assert (
            c.scalar(
                text("select count(*) from memberships where family_id=:home"),
                {"home": current["familyId"]},
            )
            == 5
        )


def test_second_child_keeps_number_when_only_one_tie_is_available(client, engine):
    a, b, _ = setup(client, engine, 928, combined=False)
    gran = register(client, 930)
    post(client, a, CREATE, form(client, engine, a, home(client, a)))
    invite = send_elder(client, a, draft(client, a, gran, index=1))
    first, second = home(client, a)["children"]
    assert first["nickname"] == second["nickname"]
    assert not first["pendingElderInvitations"] and not second["linkedElders"]
    assert second["pendingElderInvitations"] == [{"invitationId": invite["invitationId"]}]
    assert all(not x["pendingElderInvitations"] for x in home(client, b)["children"])
    assert not items(client, a, OPTIONS)
    respond(client, gran, invite)
    (choice,) = items(client, a, OPTIONS)
    assert choice["childRef"] == second["childRef"] and choice["childNumber"] == 2
    assert not home(client, a)["children"][1]["pendingElderInvitations"]
    assert choice["recipients"][0]["invitationTail"] == invite["invitationId"][-6:].upper()
    assert not items(client, gran)
