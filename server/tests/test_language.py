from concurrent.futures import ThreadPoolExecutor
from time import sleep

from sqlalchemy import text

from .support import bearer
from .test_child_registration import CREATE, actor_id, form, pair


def test_language_tracks(client, engine):
    a, b, home = pair(client, 9695)
    path = "/v1/language-progress"

    def read(user):
        return client.get(path, headers=bearer(user)).json()["children"]

    def save(user, body, status=200):
        assert client.post(path, headers=bearer(user), json=body).status_code == status

    def child():
        data = form(client, engine, a, home)
        assert client.post(CREATE, headers=bearer(a), json=data).status_code == 200
        home["rosterVersion"] += 1

    child()
    ref = read(a)[0]["authorization"]
    base = {
        "authorization": ref,
        "language": "英语",
        "textbook": "小小英语",
        "track": "主线",
        "level": "1",
        "unit": "3",
        "sound": "",
        "observation": "主动说过",
        "revision": 0,
    }
    save(a, base)
    save(a, base, 409)
    save(a, base | {"track": "拼读", "sound": "sh"})
    save(a, base | {"textbook": "第二册"})
    save(a, base | {"language": "中文"})
    child()
    assert sorted(len(c["entries"]) for c in read(a)) == [0, 4]
    assert not read(b)
    save(b, base, 409)
    with engine.begin() as conn:
        conn.execute(
            text("""INSERT INTO child_managers(child_id,account_id,role)
        SELECT child_id,:actor,'joint' FROM child_managers WHERE authorization_ref=:ref"""),
            {"actor": actor_id(conn, b), "ref": ref},
        )
    (other,) = read(b)
    assert len(other["entries"]) == 4 and "主动说过" not in str(other)
    update = base | {
        "authorization": other["authorization"],
        "revision": 1,
        "unit": "4",
        "observation": "",
    }
    save(b, update)
    entries = next(c["entries"] for c in read(a) if c["authorization"] == ref)
    assert any(e["unit"] == "4" and e["observation"] == "主动说过" for e in entries)
    assert "主动说过" not in str(read(b))
    assert any(e["unit"] == "3" and e["sound"] == "sh" for e in entries)
    with engine.begin() as conn:
        conn.execute(
            text("UPDATE child_managers SET suspended_at=now() WHERE authorization_ref=:r"),
            {"r": other["authorization"]},
        )
    assert not read(b)
    save(b, update | {"revision": 2}, 409)


def test_expiry_during_lock_wait(client, engine):
    owner, reader, home = pair(client, 9697)
    path = "/v1/language-progress"
    data = form(client, engine, owner, home)
    assert client.post(CREATE, headers=bearer(owner), json=data).status_code == 200
    with engine.begin() as conn:
        ref = conn.scalar(
            text("""INSERT INTO child_managers(child_id,account_id,role,ends_at)
            SELECT child_id,:b,'joint',clock_timestamp()+interval '2 seconds'
            FROM child_managers WHERE account_id=:a RETURNING authorization_ref"""),
            {"a": actor_id(conn, owner), "b": actor_id(conn, reader)},
        )
    body = {
        "authorization": str(ref),
        "language": "中文",
        "textbook": "故事",
        "track": "主线",
        "level": "1",
        "unit": "1",
        "sound": "",
        "observation": "",
        "revision": 0,
    }
    assert client.get(path, headers=bearer(reader)).json()["children"]
    with ThreadPoolExecutor(1) as pool:
        with engine.begin() as conn:
            conn.execute(
                text("""SELECT person_id FROM people WHERE person_id=(
            SELECT child_id FROM child_managers WHERE authorization_ref=:r) FOR UPDATE"""),
                {"r": ref},
            )
            reply = pool.submit(client.post, path, headers=bearer(reader), json=body)
            for _ in range(100):
                if conn.scalar(
                    text("""SELECT EXISTS(SELECT FROM pg_locks
                    WHERE NOT granted AND pg_backend_pid()=ANY(pg_blocking_pids(pid)))""")
                ):
                    break
                sleep(0.01)
            else:
                raise AssertionError("writer did not wait")
            conn.execute(text("SELECT pg_sleep(2.1)"))
        assert reply.result().status_code == 409
    assert not client.get(path, headers=bearer(reader)).json()["children"]
    assert client.post(path, headers=bearer(reader), json=body).status_code == 409
    assert not client.get(path, headers=bearer(owner)).json()["children"][0]["entries"]
