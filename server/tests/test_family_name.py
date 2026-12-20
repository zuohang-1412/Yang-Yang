from .test_admin import change, lists, seed
from .test_child_registration import context
from .test_family_relations import LABEL, graph, node
from .test_parent_invitations import home, post, setup

URL = "/v1/rosters/name"


def test_family_name(client, engine):
    a, b, x, _, _ = seed(client, engine, 8750)
    other, _, _ = setup(client, engine, 8760)
    foreign = home(client, other)

    def request(h):
        return context(h) | {"previousName": h["name"], "name": "  晴天  "}

    h = home(client, a)
    ref = node(graph(client, a, h), x["profile"]["nickname"])["memberRef"]
    change(client, a, "assign", ref)
    post(client, x, URL, request(home(client, a)), 404)
    change(client, a, "allow_name", ref)
    h = home(client, a)
    post(client, a, LABEL, context(h) | {"memberRef": ref, "label": "外婆"})
    before = graph(client, a, h)
    roster = lists(client, x)[0]
    post(client, x, URL, request(foreign), 404)
    for bad in ("  ", "长" * 33, "晴\n天", "晴\u202e天"):
        post(client, a, URL, request(h) | {"name": bad}, 422)
    post(client, x, URL, request(h))
    assert lists(client, x) == [roster | {"name": "晴天"}]
    assert home(client, a) == h | {"name": "晴天"}
    assert home(client, b)["name"] == "晴天"
    assert home(client, other) == foreign
    assert graph(client, a, h)["members"] == before["members"]
    post(client, b, URL, request(h), 409)
    change(client, a, "deny_name", ref)
    assert not lists(client, x)[0]["canRename"]
    post(client, x, URL, request(home(client, a)), 404)
    change(client, a, "allow_name", ref)
    change(client, a, "cancel", ref)
    post(client, x, URL, request(home(client, a)), 404)
    change(client, a, "assign", ref)
    assert not lists(client, x)[0]["canRename"]
