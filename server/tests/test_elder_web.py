from uuid import uuid4

import pytest

from .conftest import isolated_database


@pytest.fixture(scope="module")
def engine():
    with isolated_database() as db:
        yield db


def test_link_is_not_authority(client):
    link = str(uuid4())
    page = client.get("/elder")
    assert page.status_code == 200
    assert "no-store" in page.headers["cache-control"]
    assert "本人" in page.text
    for action in ("view", "download", "forward", "comment"):
        result = client.post("/elder/access", json={"link": link, "action": action})
        assert result.status_code == 403
        assert "no-store" in result.headers["cache-control"]


def check_access(client, owner, family, reader, items, engine):
    from itertools import product

    from .support import credentials
    from .test_parent_invitations import post

    def manage(**kwargs):
        return post(
            client,
            owner,
            "/v1/elder-web",
            {
                "family": family,
                "reader": reader,
                "tickets": [{"text": i["ticket"]} for i in items[:2]],
            }
            | kwargs,
        )

    def visit(action, status=200, **kwargs):
        r = client.post("/elder/access", json=dict(link=link, action=action, **kwargs))
        assert r.status_code == status
        return r.json()

    for comment, download, forward in product([False, True], repeat=3):
        rights = {"comment": comment, "download": download, "forward": forward}
        grant = manage(action="create", minutes=60, **rights)
        link = grant["link"]

        proof = credentials(8853)
        proof.pop("device")
        visit("login", 403, **proof)
        visit(
            "login",
            403,
            confirmed=True,
            phone=credentials(8854)["phone"],
            password=credentials(8854)["password"],
        )
        visit("view", 403, token=owner["token"])
        token = visit("login", confirmed=True, **proof)["token"]
        assert visit("view", token=token)["image"]
        assert visit("view", token=token, index=1)["image"]
        visit("view", 403, token=token, index=2)
        assert client.get("/v1/me", headers={"Authorization": "Bearer " + token}).status_code != 200
        for action, allowed in rights.items():
            visit(action, 200 if allowed else 403, token=token, message="真好")
        assert manage()["events"]
        if not any(rights.values()):
            expire(engine, link)
            visit("login", 403, confirmed=True, **proof)
        else:
            from yangyang import access

            checks = access.evidence()
            if all(rights.values()):
                from concurrent.futures import ThreadPoolExecutor
                from time import monotonic, sleep

                from sqlalchemy import text

                blocked = text(
                    "SELECT EXISTS (SELECT 1 FROM pg_locks "
                    "WHERE NOT granted AND pg_backend_pid() = ANY(pg_blocking_pids(pid)))"
                )
                for action in ("view", "download"):
                    with ThreadPoolExecutor() as pool:
                        with engine.begin() as conn:
                            conn.execute(
                                text("SELECT 1 FROM elder_web WHERE link=:link FOR UPDATE"),
                                {"link": link},
                            )
                            future = pool.submit(visit, action, 403, token=token)
                            deadline = monotonic() + 5
                            while not conn.scalar(blocked):
                                assert monotonic() < deadline
                                sleep(0.02)
                            checks["identity"] = False
                        future.result()
                    checks["identity"] = True
                checks["identity"] = False
                assert not any(manage(action="revoke", link=link).values())
                checks["identity"] = True
                visit("login", 403, confirmed=True, **proof)
            else:
                manage(action="revoke", link=link)
        visit("view", 403, token=token)
        visit("download", 403, token=token)

    link = manage(action="create", minutes=10, download=True)["link"]
    token = visit("login", confirmed=True, **proof)["token"]
    second = visit("login", confirmed=True, **proof)["token"]
    visit("view", 403, token=token)
    return {"link": link, "token": second, "action": "download", "index": 1}


def check_care_boundary(client, owner, elder, read, reader):
    from datetime import UTC, datetime

    from .support import credentials
    from .test_care_grants import GRANTS, SAMPLE, answer, request_for
    from .test_elder_invitations import draft, respond, send_elder
    from .test_invitations import register
    from .test_parent_invitations import post

    helper = register(client, 8835)
    respond(
        client,
        helper,
        send_elder(client, owner, draft(client, owner, helper, "maternal_grandfather")),
    )
    grant = post(client, owner, GRANTS, request_for(client, owner, helper))
    answer(client, helper, grant)
    sample = {
        "grantId": grant["grantId"],
        "category": "sleep",
        "requestId": str(uuid4()),
        "occurredMs": int(datetime.now(UTC).timestamp() * 1000) - 1000,
    }
    post(client, helper, SAMPLE, sample)
    body = {
        "family": read["family"],
        "reader": reader,
        "tickets": [{"text": read["ticket"]}],
        "action": "create",
        "minutes": 60,
    }
    link = post(client, owner, "/v1/elder-web", body)["link"]

    def login(n):
        proof = credentials(n)
        proof.pop("device")
        return client.post(
            "/elder/access", json=dict(link=link, action="login", confirmed=True, **proof)
        )

    assert login(8835).status_code == 403
    token = login(8833).json()["token"]
    params = {"link": link, "action": "view", "token": token}
    assert client.post("/elder/access", json=params).status_code == 200
    post(client, elder, SAMPLE, sample | {"requestId": str(uuid4())}, 404)
    assert (
        client.post(SAMPLE, json=sample, headers={"Authorization": "Bearer " + token}).status_code
        == 401
    )
    # The care grant, web login and group ticket are all distinct from an album room.
    url = "/v1/collaboration"
    query = {"family": read["family"], "album": "宝宝"}
    assert (
        client.post(url, json=query, headers={"Authorization": "Bearer " + token}).status_code
        == 401
    )
    for user in (helper, elder):
        assert post(client, user, url, query)["rooms"] == []
        for action in ("upload", "download", "like", "comment"):
            post(
                client,
                user,
                url,
                query | {"action": action, "room": link, "entry": read["ticket"]},
                403,
            )
    return params


def expire(engine, link):
    from sqlalchemy import text

    with engine.begin() as conn:
        conn.execute(
            text("UPDATE elder_web SET expires=now()-interval '1 second' WHERE link=:link"),
            {"link": link},
        )
