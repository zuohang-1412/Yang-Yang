from concurrent.futures import ThreadPoolExecutor
from uuid import uuid4

import pytest

from .conftest import isolated_database
from .test_care_grants import GRANTS, answer, bootstrap, post, request_for

LIMIT = "/v1/expenses/gift-exchange"


@pytest.fixture(scope="module")
def engine():
    with isolated_database() as db:
        yield db


def test_gift_permissions(client, engine):
    owner, other, recipient = bootstrap(client, engine, 9711)
    grant = post(client, owner, GRANTS, request_for(client, owner, recipient))
    answer(client, recipient, grant)
    base = {"grantId": grant["grantId"], "action": "view"}

    def view(user=recipient, status=200):
        return post(client, user, LIMIT, base, status)

    view(other, 404)
    assert not view()["books"]
    key = str(uuid4())
    cmd = dict(base, action="book", giftId=key, spent=12345, received=0, revision=0)
    post(client, recipient, LIMIT, cmd, 404)
    with ThreadPoolExecutor(2) as pool:
        results = list(pool.map(lambda _: post(client, owner, LIMIT, cmd), range(2)))
    assert results[0] == results[1]
    assert view()["books"] == [{"spent": 12345, "received": 0}]
    assert not view()["notes"]
    note = dict(
        base, action="note", giftId=key, note="同学", person="虚构", occasion="婚礼", revision=1
    )
    post(client, owner, LIMIT, note)
    assert view()["notes"][0]["note"] == "同学"
    post(
        client,
        owner,
        LIMIT,
        dict(base, action="removeBook", giftId=key.upper().replace("-", ""), revision=2),
    )
    assert "12345" not in str(view()) and key not in str(view())
    assert view()["notes"] == [{"note": "同学", "person": "虚构", "occasion": "婚礼"}]
    post(client, owner, LIMIT, cmd, 409)
    post(client, owner, LIMIT, dict(base, action="removeNote", giftId=key.upper(), revision=3))
    assert not view()["notes"]
    post(client, owner, LIMIT, dict(cmd, revision=4))
    post(client, owner, LIMIT, dict(note, revision=5))
    from sqlalchemy import text

    with engine.begin() as conn:
        conn.execute(
            text("update care_grants set ends_at=clock_timestamp() where grant_id=:id"),
            {"id": base["grantId"]},
        )
    view(recipient, 409)
    view(owner, 409)
