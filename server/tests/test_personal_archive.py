from concurrent.futures import ThreadPoolExecutor
from uuid import uuid4

from .support import bearer, credentials
from .test_child_registration import pair
from .test_families import ACCEPT, send
from .test_invitations import register


def test_personal_archive(client):
    a, b, home = pair(client, 3981)
    c = register(client, 3983)
    path = "/v1/personal-archive"

    def read(who):
        return client.get(path, headers=bearer(who)).json()

    def change(version):
        return client.post(
            path,
            headers=bearer(a),
            json={
                "owner": a["profile"]["yangyangId"],
                "story": story,
                "version": version,
                "archived": version == 0,
            },
        )

    story = str(uuid4())
    initial = read(a)["active"]
    assert initial[0]["family"] == home["familyId"]
    assert not read(a)["ended"]
    with ThreadPoolExecutor(2) as pool:
        assert sorted(r.status_code for r in pool.map(change, [0, 0])) == [200, 409]
    assert read(a)["items"] == [{"story": story, "version": 1, "archived": True}]
    assert not read(b)["items"]
    other = client.post("/v1/sessions", json=credentials(3981)).json()
    assert not read(other)["trusted"] and not read(other)["items"]
    body = {"owner": a["profile"]["yangyangId"], "story": story, "version": 1, "archived": False}
    for who in [other, b]:
        assert client.post(path, headers=bearer(who), json=body).status_code == 409
    body = {"familyId": home["familyId"], "action": "preview", "rosterVersion": 0}
    body["rosterVersion"] = client.post("/v1/partnership", headers=bearer(b), json=body).json()[
        "rosterVersion"
    ]
    body["action"] = "end"
    assert client.post("/v1/partnership", headers=bearer(b), json=body).status_code == 200
    assert read(a)["ended"] == read(b)["ended"] and len(read(a)["ended"]) == 1
    assert client.post(ACCEPT, json=send(client, a, c), headers=bearer(c)).status_code == 200
    assert read(a)["ended"] == initial
    assert read(a)["active"] == read(c)["active"] != initial
    assert not read(c)["items"] and not read(c)["ended"]
    assert read(a)["items"][0]["archived"]
    assert change(1).status_code == 200
    assert change(0).status_code == 409
    assert not read(a)["items"][0]["archived"]
