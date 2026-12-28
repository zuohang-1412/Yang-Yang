from concurrent.futures import ThreadPoolExecutor
from uuid import uuid4

from sqlalchemy import select, update

from yangyang.identity.models import Account, DeviceSession

from .support import bearer, credentials
from .test_invitations import register


def test_story_links(client, engine):
    a, other = register(client, 9946), register(client, 9947)
    b = client.post("/v1/sessions", json=credentials(9946) | {"device": "android"}).json()
    url = "/v1/story-links"

    def call(user, action, ref, selection=""):
        return client.post(
            url, headers=bearer(user), json={"action": action, "ref": ref, "selection": selection}
        )

    first, second, third = [str(uuid4()) for _ in range(3)]
    for ref in [first, second, third]:
        for _ in range(2):
            assert call(a, "create", ref, "fiction").status_code == 200
        assert call(a, "create", ref, "changed").status_code == 409
        assert call(other, "claim", ref).status_code == 409
        assert call(other, "withdraw", ref).status_code == 409
        assert call(a, "claim", ref).status_code == 409
        assert call(b, "claim", ref).status_code == 409
    with engine.begin() as conn:
        conn.execute(
            update(DeviceSession)
            .where(
                DeviceSession.account_id
                == select(Account.account_id)
                .where(Account.public_id == a["profile"]["yangyangId"])
                .scalar_subquery()
            )
            .values(trusted=True)
        )
    assert "fiction" not in call(b, "list", "").text
    for _ in range(2):
        assert call(a, "withdraw", first).status_code == 200
        assert call(b, "claim", first).status_code == 409
        assert call(b, "claim", second).json()["selection"] == "fiction"
        assert call(a, "withdraw", second).status_code == 409
    with ThreadPoolExecutor(2) as pool:
        results = list(
            pool.map(
                lambda args: call(*args).status_code, [(a, "withdraw", third), (b, "claim", third)]
            )
        )
    assert sorted(results) == [200, 409]
