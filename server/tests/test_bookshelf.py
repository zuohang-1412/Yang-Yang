from uuid import uuid4

from sqlalchemy import text

from .support import bearer
from .test_child_registration import pair


def test_versioned_handoff(client, engine):
    owner, reader, _home = pair(client, 6941)
    outsider, _, _ = pair(client, 6943)
    path = "/v1/bookshelf"

    def board(user):
        response = client.get(path, headers=bearer(user))
        assert response.status_code == 200
        return response.json()

    def send(user, data, status=200):
        response = client.post(path, headers=bearer(user), json=data)
        assert response.status_code == status
        return response.json()

    link = next(c for c in board(owner)["contacts"] if c["owner"] != c["reader"])
    base = {
        "action": "add",
        "title": "小岛",
        "language": "中文",
        "level": "A",
        "edition": "一",
        "medium": "绘本",
        "chapter": "风",
        "position": 18,
        "mode": "joint",
        "question": "私人提问",
        "subject": "豆豆",
        "owner": link["owner"],
        "reader": "",
    }
    for change in [
        {},
        {"language": "英文"},
        {"level": "B"},
        {"edition": "二"},
        {"medium": "音频"},
        {"medium": "纸书"},
    ]:
        add = base | change | {"book": str(uuid4()), "revision": 0}
        send(owner, add)
        send(owner, add, 409)
    books = board(owner)["books"]
    assert len(books) == 6 and not board(reader)["books"]
    for medium in ("纸书", "音频"):
        fresh = base | {
            "book": str(uuid4()),
            "revision": 0,
            "medium": medium,
            "edition": "未读",
            "position": 0,
            "mode": "",
            "question": "",
            "chapter": "",
        }

        def item(response, fresh=fresh):
            return next(b for b in response["books"] if b["book"] == fresh["book"])

        blank = item(send(owner, fresh))
        assert blank["position"] == blank["joint"] == blank["solo"] == 0
        first = {
            "action": "read",
            "book": fresh["book"],
            "revision": 1,
            "mode": "solo",
            "chapter": "开头",
            "position": 0,
        }
        if medium == "纸书":
            send(owner, first, 422)
            first["position"] = 1
        done = item(send(owner, first))
        assert done["position"] == first["position"] and done["solo"] == 1
    grant = {"action": "grant", "book": books[0]["book"], "revision": 1, "reader": link["reader"]}
    send(outsider, grant, 409)
    send(owner, grant | {"reader": link["owner"]}, 409)
    send(owner, grant | {"reader": board(outsider)["contacts"][0]["owner"]}, 409)
    send(owner, grant)
    (shared,) = board(reader)["books"]
    assert "私人提问" not in str(shared) and not board(outsider)["books"]
    read = {
        "action": "read",
        "book": grant["book"],
        "revision": 2,
        "mode": "solo",
        "position": 4,
        "chapter": "回看",
        "question": "另一个问题",
    }
    send(reader, read | {"book": books[1]["book"], "revision": 1}, 409)
    send(reader, grant | {"revision": 2}, 409)
    send(reader, {"action": "revoke", "book": grant["book"], "revision": 2}, 409)
    send(outsider, read, 409)
    send(reader, read)
    send(reader, read, 409)
    (updated,) = board(reader)["books"]
    assert (updated["solo"], updated["joint"], updated["position"]) == (1, 1, 4)
    own = board(owner)
    assert "另一个问题" not in str(own)
    assert all(book in own["books"] for book in books[1:])
    send(owner, {"action": "revoke", "book": grant["book"], "revision": 3})
    send(owner, grant, 409)
    send(reader, read, 409)
    assert not board(reader)["books"]
    send(owner, grant | {"revision": 4})
    with engine.begin() as conn:
        conn.execute(
            text("UPDATE memberships SET member_ref=gen_random_uuid() WHERE member_ref=:r"),
            {"r": link["reader"]},
        )
    assert not board(reader)["books"]
    send(reader, read | {"revision": 5}, 409)
