from .support import bearer
from .test_families import ACCEPT, families, send
from .test_invitations import register


def test_end(client):
    a, b, c = [register(client, n) for n in (6811, 6812, 6813)]
    invite = send(client, a, b)
    home = client.post(ACCEPT, json=invite, headers=bearer(b)).json()

    def act(user, action, version=1):
        return client.post(
            "/v1/partnership",
            headers=bearer(user),
            json={"familyId": home["familyId"], "action": action, "rosterVersion": version},
        )

    assert act(c, "end").status_code == 404
    assert act(a, "stop").json()["outgoing"] == "stopped"
    assert act(b, "preview").json()["outgoing"] == "active"
    assert act(b, "preview").json()["incoming"] == "stopped"
    assert act(b, "end").status_code == 409
    assert act(b, "end", 2).json()["incoming"] == "ended"
    assert act(a, "preview", 3).json()["outgoing"] == "ended"
    assert client.post(ACCEPT, json=invite, headers=bearer(b)).status_code == 409
    for user in (a, b):
        assert families(client, user)[0]["members"][1]["relation"] == "member"


def test_preserve_child(client, engine):
    from .test_family_relations import graph
    from .test_parent_invitations import decide, home, invitation, post, setup

    a, b, _ = setup(client, engine, 6821)
    decide(client, b, invitation(client, b), "father")
    before = home(client, a)
    links = graph(client, a, before)["links"]
    post(
        client,
        a,
        "/v1/partnership",
        {"familyId": before["familyId"], "action": "end", "rosterVersion": before["rosterVersion"]},
    )
    assert graph(client, a, before)["links"] == [
        link for link in links if link["kind"] != "partner"
    ]
    assert home(client, a)["children"] == before["children"]
