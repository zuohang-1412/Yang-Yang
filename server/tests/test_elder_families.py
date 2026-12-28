from sqlalchemy import text

from .support import bearer
from .test_child_registration import CREATE, form, pair
from .test_child_roles import roles
from .test_elder_invitations import KINDS, counts, draft, respond, send_elder
from .test_families import families
from .test_invitations import register
from .test_parent_invitations import home, post, setup

HOMES = "/v1/elder-families"


def joined(client, elder):
    r = client.get(HOMES, headers=bearer(elder))
    assert r.status_code == 200 and r.headers["cache-control"] == "no-store"
    return r.json()["items"]


def test_elders_see_only_own_confirmed_relationships(client, engine):
    a, b, _ = setup(client, engine, 501, combined=False)
    people = [register(client, n) for n in range(503, 507)]
    initial = home(client, a)
    assert client.get(HOMES).status_code == 401
    invites = [
        send_elder(client, a, draft(client, a, user, kind))
        for kind, user in zip(KINDS, people, strict=True)
    ]
    for person in people:
        assert not joined(client, person)
    for i, (person, item) in enumerate(zip(people, invites, strict=True)):
        respond(client, person, item)
        assert counts(engine, initial) == (4 + i, 3 + i, 2)
        assert len(home(client, b)["members"]) == 3 + i
        assert len(home(client, b)["children"]) == 1
        for unused in people[i + 1 :]:
            assert not joined(client, unused)
    for person, kind, invite in zip(people, KINDS, invites, strict=True):
        assert joined(client, person) == [
            {
                "familyId": initial["familyId"],
                "familyName": "我们的小家",
                "ties": [
                    {
                        "childName": "豆豆",
                        "role": kind,
                        "relationId": invite["invitationId"],
                        "invitationTail": invite["invitationId"][-6:].upper(),
                        "inviterNickname": a["profile"]["nickname"],
                    }
                ],
            }
        ]
        assert not families(client, person) and not roles(client, person)
    assert not joined(client, a) and not joined(client, b)
    with engine.connect() as conn:
        assert (
            conn.scalar(
                text("SELECT count(*) FROM elder_links WHERE family_id=:family"),
                {"family": initial["familyId"]},
            )
            == 4
        )


def test_an_elder_sees_no_unrelated_children_or_unaccepted_invitations_in_home(client, engine):
    a, b, _ = setup(client, engine, 507, combined=False)
    person = register(client, 509)
    initial = home(client, a)
    post(client, a, CREATE, form(client, engine, a, initial) | {"nickname": "暖暖"})
    first = send_elder(client, a, draft(client, a, person))
    second = send_elder(client, b, draft(client, b, person, index=1))
    respond(client, person, first)
    view = joined(client, person)
    assert len(view) == 1 and len(view[0]["ties"]) == 1
    assert "暖暖" not in str(view)
    respond(client, person, second)
    view = joined(client, person)
    assert len(view) == 1
    assert {t["childName"] for t in view[0]["ties"]} == {"豆豆", "暖暖"}
    assert counts(engine, initial) == (5, 3, 2)
    assert not roles(client, person)


def test_same_family_names_do_not_merge_elder_views(client, engine):
    person = register(client, 510)
    for n, name in ((511, "小豆"), (513, "小满")):
        a, _, initial = pair(client, n)
        post(client, a, CREATE, form(client, engine, a, initial) | {"nickname": name})
        item = send_elder(client, a, draft(client, a, person))
        respond(client, person, item)
    result = joined(client, person)
    assert len(result) == 2
    assert all(len(h["ties"]) == 1 for h in result)
    assert {h["ties"][0]["childName"] for h in result} == {"小豆", "小满"}


def test_own_family_management_and_another_homes_elder_rights_are_independent(client, engine):
    elder, partner, own = pair(client, 515)
    post(client, elder, CREATE, form(client, engine, elder, own) | {"nickname": "小芽"})
    sender, _, _ = setup(client, engine, 517, combined=False)
    invitation = send_elder(client, sender, draft(client, sender, elder))
    respond(client, elder, invitation)
    (private,) = families(client, elder)
    assert private["familyId"] == own["familyId"]
    assert private["children"][0]["nickname"] == "小芽"
    assert private["children"][0]["canInviteElder"]
    assert [row["childName"] for row in roles(client, elder)] == ["小芽"]
    (limited,) = joined(client, elder)
    assert limited["ties"] == [
        {
            "childName": "豆豆",
            "role": KINDS[0],
            "relationId": invitation["invitationId"],
            "invitationTail": invitation["invitationId"][-6:].upper(),
            "inviterNickname": sender["profile"]["nickname"],
        }
    ]
    assert not joined(client, partner)
    assert len(families(client, partner)) == 1
