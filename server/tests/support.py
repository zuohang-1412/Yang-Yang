def credentials(n):
    return {"phone": f"1390000{n:04d}", "password": f"fictional-test-{n}", "device": "ios"}


def bearer(session):
    return {"Authorization": "Bearer " + session["token"]}
