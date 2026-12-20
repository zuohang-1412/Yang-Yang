from .support import bearer
from .test_child_roles import roles
from .test_elder_invitations import draft, respond, send_elder
from .test_families import families
from .test_invitations import register
from .test_parent_invitations import home, post, setup

URL = "/v1/rosters"


def seed(client, engine, n):
    a, b, _ = setup(client, engine, n, combined=False)
    x, y, z = [register(client, n + i) for i in (2, 3, 4)]
    for u in (x, y):
        respond(client, u, send_elder(client, a, draft(client, a, u)))
    return a, b, x, y, z


def lists(client, u):
    return client.get(URL, headers=bearer(u)).json()["items"]


def change(client, u, action, target, status=200, owner=None):
    h = home(client, owner or u)
    return post(
        client,
        u,
        URL,
        {
            "familyId": h["familyId"],
            "rosterVersion": h["rosterVersion"],
            "action": action,
            "target": target,
        },
        status,
    )


def test_independent_admins(client, engine):
    a, b, x, y, z = seed(client, engine, 8700)
    refs = {p["name"]: p["ref"] for p in lists(client, a)[0]["people"]}
    first, second = [refs[u["profile"]["nickname"]] for u in (x, y)]
    change(client, a, "assign", home(client, a)["children"][0]["childRef"], 409)
    change(client, a, "assign", first)
    change(client, b, "assign", second)
    assert lists(client, x) and lists(client, y)
    assert not roles(client, x) and not families(client, x)
    change(client, x, "assign", second, 404, a)
    change(client, x, "remove", second, 409, a)
    inv = send_elder(client, x, draft(client, a, z))
    change(client, a, "cancel", first)
    assert not lists(client, x) and lists(client, y)
    respond(client, z, inv, status=409)
    send_elder(client, x, draft(client, a, z), 404)
    change(client, x, "remove", first, 404, a)
    change(client, y, "remove", first, owner=a)
    assert len(home(client, a)["members"]) == 3
    assert len(home(client, a)["children"]) == 1


def test_replacement_and_stale_version(client, engine):
    a, b, x, y, z = seed(client, engine, 8710)
    initial = lists(client, a)[0]
    one, two = [p["ref"] for p in initial["people"] if p["candidate"]]
    change(client, a, "assign", one)
    change(client, b, "assign", one, 409)
    post(
        client,
        b,
        URL,
        {
            "familyId": initial["familyId"],
            "rosterVersion": initial["rosterVersion"],
            "action": "assign",
            "target": two,
        },
        409,
    )
    change(client, a, "assign", two)
    assert not lists(client, x) and lists(client, y)
    respond(client, z, send_elder(client, y, draft(client, a, z)))
    assert len(home(client, a)["members"]) == 5
