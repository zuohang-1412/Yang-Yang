def request_code(client, suffix):
    result = client.post("/v1/challenges", json={"phone": f"1000000{suffix:04d}"})
    assert result.status_code == 200
    body = result.json()
    assert body["retryAfter"] == 60 and body["expiresIn"] == 300
    assert len(body["developmentCode"]) == 6
    return {
        "challengeId": body["challengeId"],
        "code": body["developmentCode"],
        "nickname": "小禾",
        "device": "ios",
    }


def bearer(session):
    return {"Authorization": "Bearer " + session["token"]}
