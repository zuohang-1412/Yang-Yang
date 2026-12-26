from uuid import uuid4

from sqlalchemy import text

from .support import bearer, credentials
from .test_care_grants import bootstrap
from .test_parent_invitations import post

URL = "/v1/stories"


def test_independent_stories(client, engine):
    parent, other, gran = bootstrap(client, engine, 8653)

    def board(user):
        return client.get(URL, headers=bearer(user)).json()

    (target,) = board(parent)["targets"]
    assert target["person"].startswith("member:")
    event = str(uuid4())

    def act(user, action, status=200, **kw):
        return post(client, user, URL, dict(event=event, action=action, **kw), status)

    data = {"target": target["ticket"], "day": "2025-01-01", "quote": "爸爸的鞋"}
    for _ in range(2):
        act(parent, "create", **data)
    act(parent, "create", 409, **(data | {"quote": "不同"}))
    post(client, parent, URL, dict(event=str(uuid4()), action="create", **data))
    assert len(board(parent)["items"]) == 2
    assert not board(gran)["items"]
    act(gran, "write", 409, quote="太早")
    for _ in range(2):
        act(parent, "invite")
    assert "爸爸的鞋" not in str(board(gran))
    act(other, "write", 409, quote="冒名")
    for _ in range(2):
        act(gran, "write", quote="姥姥的鞋")
        act(parent, "share")
    assert "姥姥的鞋" not in str(board(parent))
    (got,) = board(gran)["items"]
    assert got["received"] == "爸爸的鞋" and got["source"] == target["parent"]
    assert got["mine"] == "姥姥的鞋" and not got["shared"]
    assert not board(other)["items"]
    act(parent, "share", 409, quote="姥姥的鞋")
    # Login succeeds, but this second device has not been approved.
    fresh = client.post("/v1/sessions", json=credentials(8655) | {"device": "android"}).json()
    assert fresh["profile"] == gran["profile"]
    assert not client.get("/v1/devices", headers=bearer(fresh)).json()["here"]["trusted"]
    before = board(gran)
    denied = client.get(URL, headers=bearer(fresh))
    assert denied.status_code == 403 and denied.json() == {"code": "trusted_device_required"}
    for action in ("share", "withdraw"):
        assert act(fresh, action, 403) == denied.json()
    assert board(gran) == before
    assert "姥姥的鞋" not in str(board(parent))
    act(gran, "share")
    assert [x["received"] for x in board(parent)["items"] if x["received"]] == ["姥姥的鞋"]
    for _ in range(2):
        act(parent, "withdraw")
    act(parent, "share", 409)
    (item,) = board(gran)["items"]
    assert item["mine"] == "姥姥的鞋" and not item["received"]
    with engine.begin() as db:
        db.execute(
            text(
                "update child_managers set ends_at=clock_timestamp() where child_id in (select child from family_stories where event=:event)"
            ),
            {"event": event},
        )
    assert not board(gran)["items"]
    act(gran, "share", 409)


def test_story_midnight():
    from datetime import UTC, date, datetime

    from yangyang.stories import story_day

    assert story_day(datetime(2026, 12, 25, 15, 59, 59, tzinfo=UTC)) == date(2026, 12, 25)
    assert story_day(datetime(2026, 12, 25, 16, tzinfo=UTC)) == date(2026, 12, 26)
