from uuid import uuid4

from sqlalchemy import text

from mock_review import approve

from .support import bearer
from .test_child_roles import actor_id
from .test_invitations import register
from .test_solo import SOLO, permit, post


def test_person_history(client, engine):
    parent, kid, other = [register(client, n) for n in range(9701, 9704)]
    post(client, parent, SOLO, permit(engine, parent))
    owner = kid["profile"]["yangyangId"]
    recipient = other["profile"]["yangyangId"]

    def read(user, who=owner, target="", status=200):
        return post(client, user, "/v1/health/timeline", {"owner": who, "target": target}, status)

    def card():
        return client.get("/v1/growth", headers=bearer(parent)).json()["items"][0]

    post(
        client,
        parent,
        "/v1/growth/measurements",
        {
            "ticket": card()["ticket"],
            "requestId": str(uuid4()),
            "measured": "2025-12-01T07:09+08:00",
            "cm": "102.0",
            "kg": "16.25",
            "confirmed": True,
        },
    )
    for rev, event in enumerate(["", "loss", "permanent"]):
        post(
            client,
            parent,
            "/v1/growth/tooth",
            {
                "ticket": card()["ticket"],
                "requestId": str(uuid4()),
                "source": "UL2" if rev else "",
                "position": "UL2",
                "event": event,
                "revision": rev,
                "day": f"2025-0{rev + 1}-01",
            },
        )
    with engine.begin() as c:
        a = actor_id(c, kid)
        p = c.scalar(
            text("select child_id from child_managers where account_id=:a"),
            {"a": actor_id(c, parent)},
        )
        c.execute(text("update people set account_id=null where account_id=:a"), {"a": a})
        c.execute(text("update people set account_id=:a where person_id=:p"), {"a": a, "p": p})
        c.execute(
            text(
                "update child_origins set birth_date=current_date-interval '18 years' where child_id=:p"
            ),
            {"p": p},
        )
    ticket = card()["ticket"]
    me = parent["profile"]["yangyangId"]
    assert "16.25" in read(parent, me, ticket)["items"][0]["value"]
    read(other, recipient, ticket, 403)
    assert read(other, recipient)["items"] == []
    request = {
        "owner": owner,
        "category": "慢病",
        "action": "代记",
        "value": "虚构随访",
        "requestId": str(uuid4()),
    }
    post(client, kid, "/v1/health", request)
    before = read(kid)["items"]
    assert len(before) == 5
    assert [e["occurred"] for e in before if "UL2" in e["value"]] == [
        "2025-01-01",
        "2025-02-01",
        "2025-03-01",
    ]
    assert all(e["author"].startswith("记录人 ") for e in before if "UL2" in e["value"])
    post(
        client,
        kid,
        "/v1/bindings/independent",
        {
            "preview": client.get("/v1/bindings/independent", headers=bearer(kid)).json()["items"][
                0
            ]["preview"],
            "action": "apply",
            "ref": "",
            "receipt": approve(client.app, owner, "independent"),
        },
    )
    assert read(kid)["items"] == before
    read(parent, me, ticket, 403)
    grant = {
        "owner": owner,
        "category": "慢病",
        "action": "授权",
        "recipient": recipient,
        "minutes": 30,
    }
    post(client, kid, "/v1/health", grant | {"right": "分享"})
    read(other, status=403)
    post(client, kid, "/v1/health", grant | {"right": "查看"})
    assert [r["value"] for r in read(other)["items"]] == ["虚构随访"]
    post(client, kid, "/v1/health", grant | {"right": "查看", "minutes": 0})
    read(other, status=403)


def test_schedule_is_not_evidence(client, engine):
    user = register(client, 9705)
    post(client, user, SOLO, permit(engine, user))
    ticket = client.get("/v1/growth", headers=bearer(user)).json()["items"][0]["ticket"]

    def change(kind, **fields):
        post(
            client,
            user,
            "/v1/growth/" + kind,
            dict(ticket=ticket, requestId=str(uuid4()), **fields),
        )

    def rows():
        return post(
            client,
            user,
            "/v1/health/timeline",
            {"owner": user["profile"]["yangyangId"], "target": ticket},
        )["items"]

    for revision, day in enumerate(["2025-12-02", "2025-12-03"]):
        change("clinic", revision=revision, day=day)
    (appointment,) = rows()
    assert appointment["appointment"] and appointment["occurred"] == "2025-12-03"
    assert appointment["author"] == "我"
    change("vaccinations", project="虚构疫苗", dose=1, given="2025-12-04", clinic="虚构门诊")
    change("tooth", revision=0, source="", position="UL1", day="2025-11-03")
    change("tooth", revision=1, source="UL1", position="UL2", day="2025-11-04")
    change("clinic", revision=2, day="")
    vaccine, tooth = rows()
    assert not vaccine["appointment"] and vaccine["occurred"] == "2025-12-04"
    assert vaccine["author"] == tooth["author"] == "我"
    assert tooth["occurred"] == "2025-11-04" and "UL2" in tooth["value"]
