from concurrent.futures import ThreadPoolExecutor
from uuid import uuid4

from sqlalchemy import text

from .support import bearer
from .test_child_registration import CREATE, context, form, pair
from .test_child_roles import roles
from .test_elder_invitations import draft, respond, send_elder
from .test_invitations import register
from .test_parent_invitations import home, post, setup
from .test_solo import SOLO, permit

CHECK = "/v1/child-profile-checks"


def request_for(house, *indices):
    return context(house) | {
        "children": [{"childRef": house["children"][i]["childRef"]} for i in indices]
    }


def snapshot(engine, house):
    with engine.connect() as c:
        return c.execute(
            text("""select m.member_ref,p.person_id,p.nickname,o.created_by,l.parent_id,l.role,a.account_id
            from memberships m join people p using(person_id)
            join child_origins o on o.child_id=p.person_id
            join parent_links l on l.family_id=m.family_id and l.child_id=p.person_id
            join child_managers a on a.child_id=p.person_id
            where m.family_id=:home order by m.member_ref,l.parent_id,a.account_id"""),
            {"home": house["familyId"]},
        ).all()


def test_concurrent_registration_loser_reuses_exact_child_without_receiving_rights(client, engine):
    a, b, family = pair(client, 901)
    submissions = [
        (a, form(client, engine, a, family)),
        (b, form(client, engine, b, family, "father")),
    ]

    def submit(item):
        viewer, body = item
        return client.post(CREATE, json=body, headers=bearer(viewer))

    with ThreadPoolExecutor(max_workers=2) as pool:
        replies = list(pool.map(submit, submissions))
    assert sorted(r.status_code for r in replies) == [200, 409]
    winner = next(i for i, r in enumerate(replies) if r.status_code == 200)
    other, attempt = submissions[1 - winner]
    assert replies[1 - winner].json() == {"code": "roster_changed"}
    current = home(client, other)
    before = snapshot(engine, current)
    body = request_for(current, 0)
    check = post(client, other, CHECK, body)
    (item,) = check["items"]
    assert item["childRef"] == current["children"][0]["childRef"]
    assert item["nickname"] == "豆豆"
    assert [s["kind"] for s in item["sources"]] == [
        "registration",
        submissions[winner][1]["parentRole"],
    ]
    assert all(
        s["actorNickname"] == submissions[winner][0]["profile"]["nickname"] and s["recordedAt"]
        for s in item["sources"]
    )
    assert not roles(client, other)
    assert check == post(client, other, CHECK, body)
    assert snapshot(engine, current) == before
    with engine.connect() as c:
        assert (
            c.scalar(
                text("select used_at from child_registration_consents where consent_id=:id"),
                {"id": attempt["consentId"]},
            )
            is None
        )


def test_two_same_name_same_birthday_profiles_stay_distinct_and_sources_are_read_only(
    client, engine
):
    owner = register(client, 903)
    post(client, owner, SOLO, permit(engine, owner) | {"nickname": "豆豆"})
    first = home(client, owner)
    post(client, owner, CREATE, form(client, engine, owner, first, "father"))
    house = home(client, owner)
    assert [c["nickname"] for c in house["children"]] == ["豆豆", "豆豆"]
    refs = [c["childRef"] for c in house["children"]]
    assert len(set(refs)) == 2
    from uuid import UUID

    import pytest

    from .seed_twin_birthdays import seed

    public = owner["profile"]["yangyangId"]
    family = UUID(house["familyId"])
    with pytest.raises(ValueError):
        seed(engine, "unavailable", family)
    seed(engine, public, family)
    with pytest.raises(ValueError):
        seed(engine, public, family)
    # 注入生日会改变分龄入口，读操作的基线必须取自注入之后。
    house = home(client, owner)
    before = snapshot(engine, house)
    review = post(client, owner, CHECK, request_for(house, 1, 0))
    assert [r["childRef"] for r in review["items"]] == refs[::-1]
    assert review["sameBirthday"]
    assert "2026-03-01" not in str(review)
    for item in review["items"]:
        assert [s["kind"] for s in item["sources"]] == ["registration", "father"]
    assert len(before) == 2 and snapshot(engine, house) == before
    assert home(client, owner) == house
    post(client, owner, CHECK, request_for(house, 0, 1) | {"merge": True}, 422)
    assert snapshot(engine, house) == before


def test_review_rechecks_household_scope_version_and_target_type(client, engine):
    a, _, _ = setup(client, engine, 904, combined=False)
    b, _, _ = setup(client, engine, 906, combined=False)
    relative = register(client, 908)
    initial = home(client, a)
    old = request_for(initial, 0)
    assert client.post(CHECK, json=old).status_code == 401
    post(client, b, CHECK, old, 404)
    respond(client, relative, send_elder(client, a, draft(client, a, relative)))
    post(client, a, CHECK, old, 409)
    current = home(client, a)
    body = request_for(current, 0)
    post(client, relative, CHECK, body, 404)
    post(client, a, CHECK, body | {"children": request_for(home(client, b), 0)["children"]}, 404)
    post(client, a, CHECK, body | {"children": []}, 422)
    post(client, a, CHECK, request_for(current, 0, 0), 422)
    post(client, a, CHECK, request_for(current, 0, 0, 0), 422)
    post(client, a, CHECK, body | {"children": [{"childRef": str(uuid4())}]}, 404)
    results = post(client, a, CHECK, body)
    assert [s["kind"] for s in results["items"][0]["sources"]] == [
        "registration",
        "mother",
        "maternal_grandmother",
    ]
    assert not any(
        k in str(results)
        for k in (
            "accountId",
            "personId",
            "yangyangId",
            "childId",
            "phone",
            "birthDate",
            "grantId",
            "personalLabel",
        )
    )
    with engine.begin() as c:
        adult = c.scalar(
            text(
                "select m.member_ref from memberships m join people p using(person_id) where family_id=:id and p.account_id is not null limit 1"
            ),
            {"id": initial["familyId"]},
        )
    post(client, a, CHECK, body | {"children": [{"childRef": str(adult)}]}, 404)


def test_only_valid_managers_of_both_children_get_birthday_comparison(client, engine):
    owner, other, _ = setup(client, engine, 909, combined=False)
    current = home(client, owner)
    post(client, owner, CREATE, form(client, engine, owner, current))
    house = home(client, owner)
    with engine.begin() as c:
        assert (
            c.execute(
                text("""update child_origins set birth_date='2026-03-01' where child_id in
            (select person_id from memberships where family_id=:id)"""),
                {"id": house["familyId"]},
            ).rowcount
            == 2
        )
    body = request_for(house, 0, 1)
    visible = post(client, owner, CHECK, body)
    limited = post(client, other, CHECK, body)
    assert visible["sameBirthday"] and not limited["sameBirthday"]
    assert limited["items"] == visible["items"]
    assert not roles(client, other)
    with engine.begin() as c:
        c.execute(
            text("""update child_managers set ends_at=clock_timestamp() where child_id in
            (select person_id from memberships where family_id=:id and member_ref=:ref)"""),
            {"id": house["familyId"], "ref": house["children"][0]["childRef"]},
        )
    assert not post(client, owner, CHECK, body)["sameBirthday"]
    assert not post(client, owner, CHECK, request_for(house, 1))["sameBirthday"]


def test_no_care_record_or_private_label_disclosed_by_profile_check(client, engine):
    from .test_care_grants import GRANTS, SAMPLE, answer, bootstrap
    from .test_care_grants import request_for as care_form
    from .test_family_relations import LABEL

    owner, other, elder = bootstrap(client, engine, 911)
    house = home(client, owner)
    body = request_for(house, 0)
    before = post(client, other, CHECK, body)
    post(
        client,
        owner,
        LABEL,
        context(house) | {"memberRef": house["children"][0]["childRef"], "label": "只给我看"},
    )
    draft = care_form(client, owner, elder)
    grant = post(client, owner, GRANTS, draft)
    answer(client, elder, grant)
    post(
        client,
        elder,
        SAMPLE,
        {"grantId": grant["grantId"], "category": "sleep", "requestId": str(uuid4())},
    )
    assert post(client, other, CHECK, body) == before
    assert post(client, owner, CHECK, body) == before
    post(client, elder, CHECK, body, 404)


def test_two_profiles_keep_separate_authored_records_after_review(client, engine):
    from uuid import UUID

    from .seed_twin_birthdays import seed
    from .test_care_grants import GRANTS, SAMPLE, answer, bootstrap
    from .test_care_grants import request_for as care_form

    owner, other, elder = bootstrap(client, engine, 914)
    initial = home(client, owner)
    request = care_form(client, owner, elder)
    post(client, owner, CREATE, form(client, engine, owner, initial))
    respond(client, elder, send_elder(client, owner, draft(client, owner, elder, index=1)))
    house = home(client, owner)
    seed(engine, owner["profile"]["yangyangId"], UUID(house["familyId"]))
    for kid in house["children"]:
        data = request | context(house) | {"requestId": str(uuid4()), "childRef": kid["childRef"]}
        grant = post(client, owner, GRANTS, data)
        answer(client, elder, grant)
        post(
            client,
            elder,
            SAMPLE,
            {"grantId": grant["grantId"], "category": "sleep", "requestId": str(uuid4())},
        )

    def authored():
        with engine.connect() as c:
            return c.execute(
                text("""select g.child_id,s.sample_id,s.author_id,s.recorded_at,g.grant_id
                from care_samples s join care_grants g using(grant_id) where g.family_id=:id order by g.child_id"""),
                {"id": house["familyId"]},
            ).all()

    original = authored()
    assert len(original) == 2 and original[0][0] != original[1][0]
    before = snapshot(engine, house)
    for actor in (owner, other):
        response = post(client, actor, CHECK, request_for(house, 0, 1))
        assert response["sameBirthday"] == (actor == owner)
        assert len(response["items"]) == 2
        for item in response["items"]:
            assert [source["kind"] for source in item["sources"]] == [
                "registration",
                "mother",
                "maternal_grandmother",
            ]
        assert "sleep" not in str(response) and "sample" not in str(response)
    assert authored() == original and snapshot(engine, house) == before
