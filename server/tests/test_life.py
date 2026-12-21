from uuid import uuid4

from .support import bearer
from .test_invitations import register
from .test_parent_invitations import home, post, public, setup


def test_life(client, engine):
    a, b, _ = setup(client, engine, 9620, combined=False)
    x = register(client, 9624)
    h = home(client, a)
    url = "/v1/life"

    def board(user):
        return client.get(url, headers=bearer(user)).json()["items"]

    body = {
        "author": public(a),
        "family": h["familyId"],
        "rosterVersion": h["rosterVersion"],
        "record": str(uuid4()),
        "version": 0,
        "readers": [{"publicId": public(b)}],
        "content": "虚构风筝",
    }
    assert board(b) == []
    post(client, x, url, body, 409)
    post(client, a, url, dict(body, rosterVersion=0), 409)
    post(client, a, url, dict(body, readers=body["readers"] + [{"publicId": public(x)}]), 409)
    post(client, a, url, dict(body, original="原件"), 422)
    assert board(b) == []
    for _ in range(2):
        post(client, a, url, body)
    assert len(board(b)) == 1 and board(b)[0]["content"] == "虚构风筝"
    assert board(x) == [] and home(client, a) == h
    stop = {"author": public(a), "record": body["record"]}
    post(client, x, url + "/stop", stop, 409)
    for _ in range(2):
        post(client, a, url + "/stop", stop)
    assert board(b) == [] and board(a) == []
    post(client, a, url, body, 409)
    post(client, a, url, dict(body, version=10), 409)
    body["record"] = str(uuid4())
    post(client, a, url, body)
    post(
        client,
        a,
        "/v1/partnership",
        {"familyId": h["familyId"], "rosterVersion": h["rosterVersion"], "action": "stop"},
    )
    assert board(b) == []
    post(client, a, url, dict(body, rosterVersion=home(client, a)["rosterVersion"]), 409)


def test_stop_racing_upload(client, engine):
    from concurrent.futures import ThreadPoolExecutor

    a, b, _ = setup(client, engine, 9630, combined=False)
    h = home(client, a)
    key = {"author": public(a), "record": str(uuid4())}
    body = {
        **key,
        "family": h["familyId"],
        "rosterVersion": h["rosterVersion"],
        "version": 0,
        "readers": [{"publicId": public(b)}],
        "content": "虚构晚霞",
    }
    with ThreadPoolExecutor(2) as pool:
        upload = pool.submit(client.post, "/v1/life", headers=bearer(a), json=body)
        stop = pool.submit(post, client, a, "/v1/life/stop", key)
        assert upload.result().status_code in (200, 409)
        assert stop.result()["record"] == key["record"]
    assert client.get("/v1/life", headers=bearer(b)).json()["items"] == []
    post(client, a, "/v1/life", body, 409)
