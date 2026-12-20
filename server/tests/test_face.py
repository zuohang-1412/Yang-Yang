from concurrent.futures import ThreadPoolExecutor

from sqlalchemy import text

from .test_invitations import bearer, register


def test_face(client, engine):
    a, b, c = [register(client, i) for i in (5931, 5932, 5933)]

    def act(user, action, code="", expected=""):
        return client.post(
            "/v1/face-code",
            headers=bearer(user),
            json={
                "action": action,
                "relation": "partner_new_home",
                "code": code,
                "expected": expected,
            },
        )

    code = act(a, "issue").json()["code"]
    assert act(a, "claim", code).status_code == 409
    with ThreadPoolExecutor(2) as pool:
        results = list(pool.map(lambda u: act(u, "claim", code).status_code, [b, c]))
    assert sorted(results) == [200, 409]
    _, other = (b, c) if results[0] == 200 else (c, b)
    assert act(other, "check", code).status_code == 409
    assert act(a, "send", code, other["profile"]["yangyangId"]).status_code == 409
    assert act(a, "cancel", code).is_success
    assert act(a, "claim", code).status_code == 409
    code = act(a, "issue").json()["code"]
    assert act(b, "claim", code).is_success
    assert act(a, "check", code).json()["peer"] == [b["profile"]]
    for status in (200, 409):
        assert act(a, "send", code, b["profile"]["yangyangId"]).status_code == status
    assert act(c, "claim", code).status_code == 409
    assert client.get("/v1/partner-invitations", headers=bearer(c)).json()["items"] == []
    code = act(a, "issue").json()["code"]
    with engine.begin() as db:
        db.execute(text("update face_codes set deadline=now()"))
    assert act(b, "claim", code).status_code == 409


def test_pairing(client):
    a, b = [register(client, i) for i in (5941, 5942)]

    def act(user, action, code="", expected=""):
        return client.post(
            "/v1/face-code",
            headers=bearer(user),
            json={
                "action": action,
                "code": code,
                "expected": expected,
                "relation": "partner_new_home",
            },
        )

    code = act(a, "pair").json()["code"]
    assert len(code) == 10
    typo = ("2" if code[0] != "2" else "3") + code[1:]
    wrong = act(b, "claim", typo)
    assert wrong.status_code == 409 and wrong.json() == {"code": "face_unavailable"}
    assert act(a, "cancel", code).is_success
    assert act(b, "claim", code).status_code == 409
    code = act(a, "pair").json()["code"]
    assert act(b, "claim", code).json()["peer"] == [a["profile"]]
    assert act(b, "claim", code).status_code == 409
    assert act(a, "check", code).json()["peer"] == [b["profile"]]
    assert act(a, "send", code, b["profile"]["yangyangId"]).is_success
    assert act(b, "claim", code).status_code == 409
