from concurrent.futures import ThreadPoolExecutor
from uuid import uuid4

import pytest
from alembic import command
from alembic.config import Config
from sqlalchemy import text

from .conftest import isolated_database
from .support import bearer
from .test_care_grants import bootstrap, items, request_for
from .test_elder_invitations import draft, respond, send_elder
from .test_invitations import register
from .test_parent_invitations import post

URL = "/v1/pickups"


@pytest.fixture(scope="module")
def engine():
    with isolated_database() as db:
        yield db


def test_switch(client, engine):
    owner, partner, first = bootstrap(client, engine, 8501)
    second = register(client, 8504)
    respond(
        client,
        second,
        send_elder(client, owner, draft(client, owner, second, "maternal_grandfather")),
    )
    a = request_for(client, owner, first)
    b = request_for(client, owner, second)
    data = {k: a[k] for k in ("requestId", "familyId", "childRef", "recipientRef")}
    data.update(place="虚构云朵园", at=a["endsAt"])

    def act(user, action, rev, status=200, **kw):
        return post(
            client,
            user,
            URL,
            dict(requestId=data["requestId"], action=action, revision=rev, **kw),
            status,
        )

    def permissions():
        space = items(client, first, "/v1/spaces")[0]
        return items(client, first), post(
            client,
            first,
            "/v1/photos/list",
            {"family": space["familyId"], "member": space["member"]},
        )

    baseline = permissions()
    post(client, owner, URL, data)
    assert not items(client, partner, URL)
    assert not items(client, first, URL)[0]["place"]
    act(first, "accept", 1)
    assert permissions() == baseline
    for rev in (2, 4):
        act(owner, "invite", rev, recipientRef=b["recipientRef"])
        assert items(client, first, URL)[0]["place"] == data["place"]
        assert not items(client, second, URL)[0]["place"]
        act(second, "reject" if rev == 2 else "accept", rev + 1)
    assert not items(client, first, URL)
    assert permissions() == baseline
    act(first, "accept", 1, 409)
    assert items(client, second, URL)[0]["place"] == data["place"]
    act(owner, "revoke", 6)
    assert not items(client, second, URL)
    assert items(client, owner, URL)[0]["status"] == "待重新安排"


def sample(client, engine, n):
    owner, _, first = bootstrap(client, engine, n)
    a = request_for(client, owner, first)
    data = {k: a[k] for k in ("requestId", "familyId", "childRef", "recipientRef")}
    data.update(place="虚构园", at=a["endsAt"])
    post(client, owner, URL, data)
    return owner, first, data


def test_retry_scope(client, engine):
    owner, first, data = sample(client, engine, 8511)
    _, outsider, foreign = sample(client, engine, 8521)
    assert len(post(client, owner, URL, data)["items"]) == 1
    for key in ("familyId", "childRef", "recipientRef"):
        post(client, owner, URL, data | {key: foreign[key]}, 409)
        post(client, owner, URL, data | {key: foreign[key], "requestId": str(uuid4())}, 409)
    assert len(items(client, outsider, URL)) == 1
    post(
        client,
        outsider,
        URL,
        {"requestId": data["requestId"], "revision": 1, "action": "accept"},
        409,
    )
    assert len(items(client, first, URL)) == 1


def test_lost_relation(client, engine):
    owner, first, data = sample(client, engine, 8531)
    post(client, first, URL, {"requestId": data["requestId"], "revision": 1, "action": "accept"})
    with engine.begin() as db:
        db.execute(text("delete from elder_links where family_id=:id"), {"id": data["familyId"]})
    post(
        client,
        first,
        URL,
        {"requestId": data["requestId"], "action": "confirm", "revision": 2},
        409,
    )
    assert not items(client, first, URL)
    assert items(client, owner, URL)[0]["status"] == "待重新安排"
    with engine.begin() as db:
        db.execute(
            text(
                "delete from child_managers where child_id=(select child from pickups where id=:id)"
            ),
            {"id": data["requestId"]},
        )
    assert not items(client, owner, URL)
    post(
        client, owner, URL, {"requestId": data["requestId"], "revision": 2, "action": "revoke"}, 409
    )


def test_expiry(client, engine):
    owner, first, data = sample(client, engine, 8541)
    post(client, owner, URL, data | {"requestId": str(uuid4())})
    post(client, first, URL, {"requestId": data["requestId"], "revision": 1, "action": "accept"})
    with engine.begin() as db:
        db.execute(
            text("update pickups set at=now()-interval '3 hours' where family=:id"),
            {"id": data["familyId"]},
        )
    assert not items(client, first, URL)
    for row in items(client, owner, URL):
        assert row["status"] == "待核对"
        post(
            client,
            first,
            URL,
            {"requestId": row["requestId"], "revision": row["revision"], "action": "accept"},
            409,
        )


def test_race(client, engine):
    owner, first, data = sample(client, engine, 8551)

    def decide(user, verb):
        return client.post(
            URL,
            headers=bearer(user),
            json={"requestId": data["requestId"], "revision": 1, "action": verb},
        ).status_code

    with ThreadPoolExecutor(2) as pool:
        tasks = [pool.submit(decide, owner, "revoke"), pool.submit(decide, first, "accept")]
        assert sorted(t.result() for t in tasks) == [200, 409]
    row = items(client, owner, URL)[0]
    assert bool(items(client, first, URL)) == bool(row["active"])


def test_specific_child_and_independent_grants(client, engine):
    from .test_child_registration import CREATE, form
    from .test_family_relations import graph, node
    from .test_parent_invitations import home

    owner, first, data = sample(client, engine, 8561)
    post(
        client,
        owner,
        CREATE,
        form(client, engine, owner, home(client, owner)) | {"nickname": "暖暖"},
    )
    sibling = node(graph(client, owner, home(client, owner)), "暖暖")["memberRef"]
    post(client, owner, URL, data | {"childRef": sibling, "requestId": str(uuid4())}, 409)
    post(client, owner, URL, data | {"requestId": str(uuid4()), "place": "虚构第二园"})
    post(client, first, URL, {"requestId": data["requestId"], "revision": 1, "action": "accept"})
    assert sorted(r["place"] for r in items(client, first, URL)) == ["", data["place"]]
    post(client, owner, URL, {"requestId": data["requestId"], "revision": 2, "action": "revoke"})
    assert [r["place"] for r in items(client, first, URL)] == [""]
    assert not items(client, first)


def test_nonempty_downgrade(client, engine):
    sample(client, engine, 8571)
    cfg = Config("alembic.ini")
    with pytest.raises(RuntimeError, match="接送"), engine.begin() as conn:
        cfg.attributes["connection"] = conn
        command.downgrade(cfg, "0098")
    with engine.begin() as conn:
        assert conn.scalar(text("select version_num from alembic_version")) == "0136"
        assert conn.scalar(text("select count(*) from pickups")) > 0


@pytest.mark.parametrize("confirm", [False, True])
def test_deadline_during_scope_lock(client, engine, monkeypatch, confirm):
    from datetime import UTC, datetime, timedelta

    from yangyang.care import pickups

    owner, first, data = sample(client, engine, 8661 if confirm else 8581)
    deadline = datetime.fromisoformat(data["at"])

    if confirm:
        post(
            client, first, URL, {"requestId": data["requestId"], "action": "accept", "revision": 1}
        )
        deadline += timedelta(hours=2)

    class Clock:
        current = deadline - timedelta(seconds=1)

        @classmethod
        def now(cls, tz):
            assert tz == UTC
            return cls.current

    original = pickups.lock_scope

    def wait(*args):
        scope = original(*args)
        Clock.current = deadline
        return scope

    monkeypatch.setattr(pickups, "datetime", Clock)
    monkeypatch.setattr(pickups, "lock_scope", wait)
    post(
        client,
        first,
        URL,
        {
            "requestId": data["requestId"],
            "revision": 2 if confirm else 1,
            "action": "confirm" if confirm else "accept",
        },
        409,
    )
    assert Clock.current == deadline
    assert not items(client, first, URL)
    row = items(client, owner, URL)[0]
    assert row["status"] == "待核对" and row["revision"] == (2 if confirm else 1)


def test_confirmation(client, engine):
    owner, first, data = sample(client, engine, 8591)
    _, other, foreign = sample(client, engine, 8601)

    def access():
        space = items(client, first, "/v1/spaces")[0]
        return items(client, first), post(
            client,
            first,
            "/v1/photos/list",
            {"family": space["familyId"], "member": space["member"]},
        )

    before = access()
    req = {"requestId": data["requestId"], "revision": 1, "action": "confirm"}
    post(client, first, URL, req, 409)
    post(client, first, URL, req | {"action": "accept"})
    req["revision"] = 2
    for user in (owner, other):
        post(client, user, URL, req, 409)
    for key in ("familyId", "childRef"):
        post(client, first, URL, req | {key: foreign[key]}, 409)
    with engine.begin() as db:
        db.execute(
            text("update pickups set at=now()-interval '1 hour' where id=:id"),
            {"id": data["requestId"]},
        )
    assert items(client, owner, URL)[0]["status"] == "待核对"
    with ThreadPoolExecutor(2) as pool:
        results = list(pool.map(lambda _: post(client, first, URL, req)["items"][0], range(2)))
    assert results[0] == results[1] == post(client, first, URL, req)["items"][0]
    row = items(client, owner, URL)[0]
    assert row["status"] == "已接到" and row["revision"] == 3 and row["confirmedAt"]
    assert row["confirmedBy"] == row["active"]
    assert before == access()
    assert all(r["requestId"] != data["requestId"] for r in items(client, other, URL))
    for verb in ("revoke", "invite"):
        post(
            client,
            owner,
            URL,
            req | {"revision": 3, "action": verb, "recipientRef": data["recipientRef"]},
            409,
        )
    with engine.begin() as db:
        db.execute(
            text("update pickups set at=now()-interval '2 hours' where id=:id"),
            {"id": data["requestId"]},
        )
    assert not items(client, first, URL)
    post(client, first, URL, req, 409)
    assert items(client, owner, URL)[0]["confirmedAt"] == row["confirmedAt"]


@pytest.mark.parametrize("verb,n", [("accept", 8631), ("revoke", 8641), ("confirm", 8671)])
def test_confirm_race(client, engine, verb, n):
    owner, first, data = sample(client, engine, n)
    second = register(client, n + 3)
    respond(
        client,
        second,
        send_elder(client, owner, draft(client, owner, second, "maternal_grandfather")),
    )
    a = data["recipientRef"]
    b = request_for(client, owner, second)["recipientRef"]

    def act(user, action, revision, status=200, target=""):
        return post(
            client,
            user,
            URL,
            {
                "requestId": data["requestId"],
                "revision": revision,
                "action": action,
                "recipientRef": target,
            },
            status,
        )

    act(first, "accept", 1)
    act(owner, "invite", 2, target=b)
    act(second, "accept", 3)
    act(first, "confirm", 4, 409)
    act(owner, "invite", 4, target=a)
    act(first, "accept", 5)
    act(first, "confirm", 2, 409)
    if verb == "confirm":
        assert act(first, "confirm", 6)["items"][0]["status"] == "已接到"
        return
    act(owner, "invite", 6, target=b)

    def run(user, action):
        return client.post(
            URL,
            headers=bearer(user),
            json={"requestId": data["requestId"], "revision": 7, "action": action},
        ).status_code

    with ThreadPoolExecutor(2) as pool:
        tasks = [
            pool.submit(run, first, "confirm"),
            pool.submit(run, second if verb == "accept" else owner, verb),
        ]
        results = [f.result() for f in tasks]
    assert sorted(results) == [200, 409]
    row = items(client, owner, URL)[0]
    assert (row["status"] == "已接到") == (results[0] == 200)
    assert not row["pending"] and row["revision"] == 8


def test_returning_actor(client, engine):
    owner, first, data = sample(client, engine, 8651)
    req = {"requestId": data["requestId"], "action": "accept", "revision": 1}
    post(client, first, URL, req)
    post(client, owner, URL, req | {"action": "revoke", "revision": 2})
    post(
        client,
        owner,
        URL,
        req | {"action": "invite", "revision": 3, "recipientRef": data["recipientRef"]},
    )
    post(client, first, URL, req | {"revision": 4})
    post(client, first, URL, req | {"action": "confirm", "revision": 2}, 409)
    assert (
        post(client, first, URL, req | {"action": "confirm", "revision": 5})["items"][0]["status"]
        == "已接到"
    )


def test_confirmation_waits_for_family(client, engine, monkeypatch):
    from datetime import datetime, timedelta
    from time import sleep

    from yangyang.care import pickups

    owner, first, data = sample(client, engine, 8681)
    req = {"requestId": data["requestId"], "revision": 1, "action": "accept"}
    post(client, first, URL, req)
    deadline = datetime.fromisoformat(data["at"]) + timedelta(hours=2)

    class Clock:
        current = deadline - timedelta(seconds=1)

        @classmethod
        def now(cls, tz):
            return cls.current

    monkeypatch.setattr(pickups, "datetime", Clock)
    with ThreadPoolExecutor(1) as pool:
        with engine.begin() as lock:
            lock.execute(
                text("select 1 from families where family_id=:id for update"),
                {"id": data["familyId"]},
            ).one()
            task = pool.submit(
                post, client, first, URL, req | {"revision": 2, "action": "confirm"}, 409
            )
            for _ in range(200):
                if lock.scalar(
                    text(
                        "select exists(select from pg_stat_activity where pg_backend_pid()=any(pg_blocking_pids(pid)))"
                    )
                ):
                    break
                sleep(0.01)
            else:
                pytest.fail("未观察到家庭锁等待")
            Clock.current = deadline
        task.result()
    assert items(client, owner, URL)[0]["confirmedAt"] == ""


def test_reschedule(client, engine):
    from datetime import datetime, timedelta

    owner, partner, first = bootstrap(client, engine, 8991)
    a = request_for(client, owner, first)
    data = {k: a[k] for k in ("requestId", "familyId", "childRef", "recipientRef")}
    data.update(place="虚构地点", at=a["endsAt"])
    post(client, owner, URL, data)

    def act(user, action, rev, status=200, **kw):
        result = post(
            client,
            user,
            URL,
            dict(requestId=data["requestId"], action=action, revision=rev, **kw),
            status,
        )
        if status == 200:
            return result["items"][0]

    old = act(first, "accept", 1)["at"]
    later = (datetime.fromisoformat(old) + timedelta(days=1)).isoformat()
    act(partner, "propose", 2, 409, at=later)
    assert act(owner, "propose", 2, at=later)["at"] == old
    act(owner, "agree", 3, 409)
    assert act(first, "decline", 3)["at"] == old
    act(owner, "propose", 4, at=later)
    act(first, "agree", 3, 409)
    changed = act(first, "agree", 5)
    assert datetime.fromisoformat(changed["at"]) == datetime.fromisoformat(later)
    assert not changed["confirmedAt"]
    act(first, "agree", 5, 409)
    act(owner, "propose", 6, at=old)
    assert act(owner, "withdraw", 7)["at"] == changed["at"]
    act(first, "agree", 7, 409)
    act(owner, "propose", 8, at=old)
    with engine.begin() as db:
        db.execute(text("delete from elder_links where family_id=:id"), {"id": data["familyId"]})
    assert items(client, owner, URL)[0]["status"] == "待重新安排"
    assert not items(client, first, URL)
    second = register(client, 8994)
    respond(
        client,
        second,
        send_elder(client, owner, draft(client, owner, second, "maternal_grandfather")),
    )
    ref = request_for(client, owner, second)["recipientRef"]
    assert not act(owner, "invite", 9, recipientRef=ref)["proposed"]
    assert act(second, "accept", 10)["at"] == changed["at"]
