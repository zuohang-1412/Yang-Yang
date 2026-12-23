from sqlalchemy import text

from .support import bearer
from .test_child_registration import pair


def test_gift_copy_is_independent(client, engine):
    a, b, _ = pair(client, 5831)

    def gifts(who):
        return client.get("/v1/timeline", headers=bearer(who)).json()["items"]

    with engine.begin() as conn:
        conn.execute(
            text("""
            insert into gift_copies (id, owner, title, accepted_at, removed_at)
            select gen_random_uuid(), person_id, title, accepted, removed
            from people join accounts using(account_id)
            cross join (values ('未接收', null, null), ('本人副本', now(), null),
                        ('已删除', now(), now())) v(title, accepted, removed)
            where public_id=:owner
        """),
            {"owner": b["profile"]["yangyangId"]},
        )
    assert not gifts(a)
    assert [i["title"] for i in gifts(b)] == ["本人副本"]
    with engine.begin() as conn:
        conn.execute(text("delete from gift_copies where accepted_at is null"))
    assert [i["title"] for i in gifts(b)] == ["本人副本"]

    def preview(who):
        return client.get("/v1/archive/texts", headers=bearer(who)).json()["texts"]

    assert preview(b) == []
    with engine.begin() as conn:
        conn.execute(
            text("""
            update gift_copies set byline='虚构作者', subjects='["a","b"]', exporters='["a"]'
            where title in ('本人副本','已删除')
        """)
        )
    assert preview(b) == []
    with engine.begin() as conn:
        conn.execute(
            text("""update gift_copies set exporters='["a","b"]'
                             where title in ('本人副本','已删除')""")
        )
    assert not preview(a)
    assert preview(b)[0]["missing"]
    with engine.begin() as conn:
        conn.execute(text("update gift_copies set body='虚构正文' where title='本人副本'"))
    assert not preview(b)[0]["missing"]
    assert preview(b)[0]["body"] == "虚构正文"
    assert preview(b)[0]["accepted"]
    assert [v["title"] for v in preview(b)] == ["本人副本"]
    with engine.begin() as conn:
        conn.execute(text("update gift_copies set exporters=null where title='本人副本'"))
    assert not preview(b)
    assert gifts(b)
