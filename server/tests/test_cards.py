from base64 import b64encode
from concurrent.futures import ThreadPoolExecutor
from io import BytesIO
from uuid import UUID, uuid4, uuid5

import pytest
from PIL import Image
from sqlalchemy import event, text

from .conftest import isolated_database
from .support import bearer
from .test_care_grants import bootstrap


@pytest.fixture(scope="module")
def engine():
    with isolated_database() as db:
        yield db


def test_private_cards(client, engine):
    owner, partner, elder = bootstrap(client, engine, 8711)
    stranger, *_ = bootstrap(client, engine, 8721)
    url = "/v1/me/cards"

    def save(user, **fields):
        return client.post(url, headers=bearer(user), json=data | fields)

    def rows(user):
        response = client.get(url, headers=bearer(user))
        assert response.headers["cache-control"] == "no-store"
        return response.json()["items"]

    def ledger():
        with engine.connect() as conn:
            return conn.execute(text("select * from expenses order by author, operation")).all()

    before = ledger()
    face = BytesIO()
    Image.new("RGB", (8, 4), "blue").save(face, format="PNG")
    data = {
        "card": str(uuid4()),
        "name": "星云",
        "merchant": "虚构",
        "barcode": "00123",
        "face": b64encode(face.getvalue()).decode(),
        "amount": 8000,
        "unit": "cent",
        "form": "实体",
    }
    for invalid in (-1, True, 0.01, "5", 2147483648):
        assert save(owner, amount=invalid).status_code == 422
    for bad in [{"owner": "x"}, {"name": " "}, {"unit": "元"}, {"face": "oops"}]:
        assert save(owner, **bad).status_code == 422
    with ThreadPoolExecutor(2) as pool:
        assert all(r.is_success for r in pool.map(save, [owner, owner]))
    assert save(owner, amount=5).status_code == 409
    assert rows(owner) == [data]
    for other in (partner, elder, stranger):
        assert rows(other) == []
        assert save(other, name="另一张", amount=5, unit="visit").is_success
        assert len(rows(other)) == 1
        assert rows(owner) == [data]
    assert ledger() == before

    def clear(user):
        assert client.post(
            url + "/clear-code", headers=bearer(user), json={"card": data["card"]}
        ).is_success

    clear(partner)
    assert rows(partner)[0]["barcode"] == ""
    assert rows(owner)[0]["barcode"] == "00123"
    clear(owner)
    clear(owner)
    assert save(owner).status_code == 409
    assert rows(owner) == [data | {"barcode": ""}]
    assert ledger() == before


def test_recharge(client, engine):
    owner, peer, elder = bootstrap(client, engine, 8751)
    url = "/v1/me/cards"

    def post(path, data, actor=owner):
        return client.post(path, headers=bearer(actor), json=data)

    def book():
        return client.get("/v1/expenses", headers=bearer(owner)).json()["books"][0]

    def shelf():
        return client.get(url, headers=bearer(owner)).json()

    card = {
        "card": str(uuid4()),
        "name": "private",
        "merchant": "secret",
        "barcode": "123",
        "face": "",
        "unit": "cent",
        "amount": 8000,
        "form": "实体",
    }
    assert post(url, card).is_success
    b = book()
    data = {
        "card": card["card"],
        "operation": str(uuid4()),
        "payment": str(uuid4()),
        "relation": b["relation"],
        "amount": 20000,
        "before": 8000,
        "create": False,
    }

    def charge(**kw):
        return post(url + "/recharge", data | kw).status_code

    assert charge() == 409
    payment = {
        "author": b["owner"],
        "operation": data["payment"],
        "relation": b["relation"],
        "label": "ticket",
        "cents": 20000,
        "ownPaid": 20000,
        "peerPaid": 0,
        "beneficiary": "self",
        "uses": [{"label": "ticket", "cents": 20000}],
    }
    assert post("/v1/expenses", payment).is_success
    for x in (0, -1, True, 1.5, "2", 2147483648):
        assert charge(amount=x) == 422
    assert charge(amount=1) == 409
    for other in (peer, elder):
        assert post(url + "/recharge", data, other).status_code == 409
    with ThreadPoolExecutor(2) as pool:
        assert list(pool.map(lambda _: charge(), range(2))) == [204, 204]
    assert charge(operation=str(uuid4()), before=28000) == 409
    assert len(book()["entries"]) == 1
    assert shelf()["items"][0]["amount"] == 28000
    assert post(
        "/v1/expenses/refunds",
        {
            "author": b["owner"],
            "relation": b["relation"],
            "operation": str(uuid4()),
            "originalAuthor": b["owner"],
            "originalOperation": data["payment"],
            "cents": 1,
        },
    ).is_success
    assert shelf()["history"][0]["refunded"]
    data.update(operation=str(uuid4()), payment=str(uuid4()), before=28000, create=True)
    assert charge(amount=2147483647) == 409
    visit = str(uuid4())
    assert post(url, card | {"card": visit, "unit": "visit", "amount": 28000}).is_success
    assert charge(card=visit) == 409
    with ThreadPoolExecutor(2) as pool:
        assert list(pool.map(lambda _: charge(), range(2))) == [204, 204]
    assert len(shelf()["history"]) == 2
    assert len(book()["entries"]) == 2
    assert "secret" not in str(book())
    assert post(url, card).is_success
    assert next(c for c in shelf()["items"] if c["card"] == card["card"])["amount"] == 48000
    second, third = str(uuid4()), str(uuid4())
    for cid in (second, third):
        assert post(url, card | {"card": cid}).is_success
    payment["operation"] = str(uuid4())
    assert post("/v1/expenses", payment).is_success
    data.update(payment=payment["operation"], card=second, before=8000, operation=str(uuid4()))
    snapshot = shelf()
    assert charge() == 409
    assert shelf() == snapshot and len(book()["entries"]) == 3
    data["create"] = False
    with ThreadPoolExecutor(2) as pool:
        assert sorted(
            pool.map(lambda cid: charge(card=cid, operation=str(uuid4())), [second, third])
        ) == [204, 409]
    assert sorted(c["amount"] for c in shelf()["items"] if c["card"] in (second, third)) == [
        8000,
        28000,
    ]
    assert len(book()["entries"]) == 3

    # A partial refund invalidates an unused candidate, even with the original amount.
    payment["operation"] = str(uuid4())
    assert post("/v1/expenses", payment).is_success
    assert post(
        "/v1/expenses/refunds",
        {
            "author": b["owner"],
            "relation": b["relation"],
            "operation": str(uuid4()),
            "originalAuthor": b["owner"],
            "originalOperation": payment["operation"],
            "cents": 1,
        },
    ).is_success
    data.update(card=card["card"], before=48000, payment=payment["operation"])
    assert charge() == 409
    data.update(create=True, payment=str(uuid4()))
    assert charge(relation=str(uuid4())) == 409
    assert charge(before=28000) == 409
    assert len(book()["entries"]) == 4
    assert len(shelf()["history"]) == 3
    for actor in (peer, elder):
        assert client.get(url, headers=bearer(actor)).json() == {
            "items": [],
            "history": [],
            "adjustments": [],
        }
    shared = client.get("/v1/expenses", headers=bearer(peer)).text
    assert "储值充值" in shared
    for value in ("secret", "private", card["card"], "barcode", "merchant", '"face"'):
        assert value not in shared

    # Interrupt the transaction after both SQL inserts, before commit.
    inserted = set()

    def interrupt(conn, cursor, statement, parameters, context, executemany):
        for table in ("expenses", "card_recharges"):
            if statement.startswith("INSERT INTO " + table + " "):
                inserted.add(table)
        if len(inserted) == 2:
            raise RuntimeError("interrupted recharge")

    before = shelf()
    event.listen(engine, "after_cursor_execute", interrupt)
    try:
        with pytest.raises(RuntimeError, match="interrupted recharge"):
            charge()
    finally:
        event.remove(engine, "after_cursor_execute", interrupt)
    assert shelf() == before
    assert len(book()["entries"]) == 4
    assert charge() == 204
    assert len(book()["entries"]) == 5

    payment["operation"] = str(uuid4())
    assert post("/v1/expenses", payment).is_success
    data.update(operation=str(uuid4()), payment=payment["operation"], before=68000, create=False)
    with engine.begin() as conn:
        conn.execute(
            text("update partnerships set first_stopped=now() where invitation_id=:id"),
            {"id": b["relation"]},
        )
    assert not book()["active"]
    assert charge() == 409
    assert charge(create=True, payment=str(uuid4())) == 409
    assert len(shelf()["history"]) == 4


def test_redemption(client, engine):
    owner, peer, _elder = bootstrap(client, engine, 8761)
    url = "/v1/me/cards"

    def post(path, data, actor=owner):
        return client.post(path, headers=bearer(actor), json=data)

    def book():
        return client.get("/v1/expenses", headers=bearer(owner)).json()["books"][0]

    def shelf():
        return client.get(url, headers=bearer(owner)).json()

    card = {
        "card": str(uuid4()),
        "name": "private",
        "merchant": "secret",
        "barcode": "123",
        "face": "",
        "unit": "cent",
        "amount": 8000,
        "form": "实体",
    }
    assert post(url, card).is_success
    b = book()
    data = {
        "card": card["card"],
        "operation": str(uuid4()),
        "payment": str(uuid4()),
        "relation": b["relation"],
        "amount": 20000,
        "before": 8000,
        "create": False,
    }

    def charge(**kw):
        return post(url + "/recharge", data | kw).status_code

    assert charge(create=True) == 204
    # A pre-redemption 0106 receipt has no timestamp or split.
    with engine.begin() as conn:
        conn.execute(
            text(
                "UPDATE card_recharges SET payload=(payload::jsonb - 'recorded')::json WHERE payment=:p"
            ),
            {"p": data["payment"]},
        )
    legacy = shelf()["history"][0]
    assert legacy["recorded"] == "" and legacy["original"] == 0 and legacy["cash"] == 20000
    assert charge(create=True) == 204
    previous = data["payment"]
    data.update(
        operation=str(uuid4()),
        payment=str(uuid4()),
        before=28000,
        amount=7000,
        original=10000,
        coupon=1000,
        cash=2000,
        create=True,
    )

    def redeem(**kw):
        return post(url + "/redeem", data | kw).status_code

    assert redeem(cash=2001) == 422
    assert redeem(amount=7000.1) == 422
    assert redeem(coupon=-1) == 422
    assert redeem(amount=28001, original=31001) == 409
    assert redeem(payment=previous) == 409
    assert post(url + "/redeem", data, peer).status_code == 409
    # Interrupt the transaction after both SQL inserts, before commit.
    inserted = set()

    def interrupt(conn, cursor, statement, parameters, context, executemany):
        for table in ("expenses", "card_recharges"):
            if statement.startswith("INSERT INTO " + table + " "):
                inserted.add(table)
        if len(inserted) == 2:
            raise RuntimeError("interrupted recharge")

    before = shelf()
    event.listen(engine, "after_cursor_execute", interrupt)
    try:
        with pytest.raises(RuntimeError, match="interrupted recharge"):
            redeem()
    finally:
        event.remove(engine, "after_cursor_execute", interrupt)
    assert shelf() == before
    assert len(book()["entries"]) == 1
    with ThreadPoolExecutor(2) as pool:
        assert list(pool.map(lambda _: redeem(), range(2))) == [204, 204]
    assert redeem(cash=2001, original=10001) == 409
    assert shelf()["items"][0]["amount"] == 21000
    assert sum(e["cents"] for e in book()["entries"]) == 22000
    shared = client.get("/v1/expenses", headers=bearer(peer)).text
    for value in ("secret", "private", card["card"], "coupon", "barcode"):
        assert value not in shared
    assert (
        post(
            url + "/recharge",
            {
                "card": card["card"],
                "operation": str(uuid4()),
                "payment": data["payment"],
                "relation": b["relation"],
                "amount": 2000,
                "before": 21000,
                "create": False,
            },
        ).status_code
        == 409
    )
    first = data.copy()
    data.update(before=21000, original=20001, amount=20001, cash=0, coupon=0)
    with ThreadPoolExecutor(2) as pool:
        results = list(
            pool.map(lambda _: redeem(operation=str(uuid4()), payment=str(uuid4())), range(2))
        )
    assert sorted(results) == [204, 409]
    assert shelf()["items"][0]["amount"] == 999
    assert len(book()["entries"]) == 2

    # Refill to the identical pre-debit balance. Replay must hit the original receipt.
    refill = {k: v for k, v in first.items() if k not in ("original", "coupon", "cash")}
    refill.update(before=999, amount=27001, operation=str(uuid4()), payment=str(uuid4()))
    assert post(url + "/recharge", refill).status_code == 204
    assert shelf()["items"][0]["amount"] == 28000
    state = shelf(), book()
    assert post(url + "/redeem", first).status_code == 204
    assert (shelf(), book()) == state
    data.update(
        operation=str(uuid4()),
        payment=str(uuid4()),
        relation=str(uuid4()),
        before=28000,
        original=2,
        amount=1,
        cash=1,
    )
    assert redeem() == 409
    assert redeem(cash=0, coupon=1) == 204
    assert shelf()["items"][0]["amount"] == 27999
    assert book() == state[1]

    # Reuse an unlinked expense once. No new cash is recorded.
    payment = {
        "author": b["owner"],
        "relation": b["relation"],
        "operation": str(uuid4()),
        "ownPaid": 1,
        "peerPaid": 0,
        "cents": 1,
        "label": "咖啡",
        "beneficiary": "self",
        "uses": [{"label": "咖啡", "cents": 1}],
    }
    assert post("/v1/expenses", payment).is_success
    paid = book()
    data.update(
        before=27999,
        payment=payment["operation"],
        operation=str(uuid4()),
        relation=b["relation"],
        create=False,
    )
    assert redeem() == 204
    assert redeem(before=27998, operation=str(uuid4())) == 409
    assert shelf()["items"][0]["amount"] == 27998
    assert book() == paid
    original = shelf()
    fix = {
        "card": card["card"],
        "operation": str(uuid4()),
        "before": 27998,
        "after": 6800,
        "reason": "原卡核对",
    }
    with ThreadPoolExecutor(2) as pool:
        assert list(pool.map(lambda _: post(url + "/adjust", fix).status_code, range(2))) == [
            204,
            204,
        ]
    corrected = shelf()
    assert corrected["history"] == original["history"] and book() == paid
    assert corrected["items"] == [original["items"][0] | {"amount": 6800}]
    assert len(corrected["adjustments"]) == 1
    assert str(uuid5(UUID(b["relation"]), corrected["adjustments"][0]["actor"])) == b["owner"]
    assert "原卡核对" not in client.get("/v1/expenses", headers=bearer(peer)).text
    assert (
        redeem(
            create=True, before=6800, operation=str(uuid4()), payment=str(uuid4()), cash=0, coupon=1
        )
        == 204
    )
    assert post(url + "/adjust", fix).status_code == 204
    assert shelf()["items"][0]["amount"] == 6799 and book() == paid


def test_shared_lessons(client, engine):
    a, b, c = bootstrap(client, engine, 8781)
    outsider, *_ = bootstrap(client, engine, 8791)
    url = "/v1/me/cards/lessons"

    def get(user):
        return client.get(url, headers=bearer(user)).json()["courses"]

    def post(user, body):
        return client.post(
            url if "count" in body else url + "/use", headers=bearer(user), json=body
        ).status_code

    def book():
        return client.get("/v1/expenses", headers=bearer(a)).json()["books"][0]

    relation = book()["relation"]
    purchase = {"operation": str(uuid4()), "relation": relation, "count": 12, "cents": 120000}
    assert post(a, purchase) == post(a, purchase) == 204
    assert not get(c) and not get(outsider)
    card = {
        "card": str(uuid4()),
        "name": "私人",
        "merchant": "虚构店",
        "barcode": "00123",
        "face": "",
        "amount": 500,
        "unit": "cent",
        "form": "实体",
    }
    assert client.post("/v1/me/cards", headers=bearer(a), json=card).status_code == 204
    payment = {
        "payment": purchase["operation"],
        "relation": relation,
        "create": False,
        "before": 500,
        "operation": str(uuid4()),
        "card": card["card"],
        "amount": 120000,
    }
    for action, fields in [
        ("recharge", {}),
        ("redeem", {"amount": 100, "cash": 120000, "coupon": 0, "original": 120100}),
    ]:
        assert (
            client.post(
                "/v1/me/cards/" + action, headers=bearer(a), json=payment | fields
            ).status_code
            == 409
        )
    assert book()["entries"][0]["cents"] == 120000
    course = get(b)[0]
    assert get(a)[0]["ownPayment"] == purchase["operation"] and course["ownPayment"] == ""
    assert course["remaining"] == 12 and not course["events"] and not course["remind"]
    assert not {"merchant", "barcode", "face", "cents"} & course.keys()

    def use(i):
        return {
            "course": course["course"],
            "operation": str(uuid4()),
            "slot": f"2025-01-01 {i:02}:00",
        }

    for enabled in (True, False):
        assert (
            client.post(
                url + "/reminder",
                headers=bearer(a),
                json={"course": course["course"], "enabled": enabled},
            ).status_code
            == 204
        )
        assert get(a)[0]["remind"] is enabled and not get(b)[0]["remind"]
    first = use(1)
    assert post(a, first | {"slot": "2999-01-01 12:00"}) == 422
    assert post(c, first) == post(outsider, first) == 404
    with ThreadPoolExecutor(2) as pool:
        assert list(pool.map(post, [a, b], [first, use(1)])) == [204, 204]
    assert post(a, first) == 204
    assert post(a, first | {"slot": use(2)["slot"]}) == 409
    assert get(a)[0]["remaining"] == 11 and len(get(b)[0]["events"]) == 1
    assert len(book()["entries"]) == 1
    for i in reversed(range(2, 12)):
        assert post(a, use(i)) == 204
    with ThreadPoolExecutor(2) as pool:
        assert sorted(pool.map(post, [a, b], [use(12), use(13)])) == [204, 409]
    last = get(a)[0]["events"][0]
    assert last["slot"] in (use(12)["slot"], use(13)["slot"])
    assert (
        post(b if last["mine"] else a, first | {"operation": str(uuid4()), "slot": last["slot"]})
        == 204
    )
    assert get(a)[0]["events"][0]["both"]
    assert get(b)[0]["remaining"] == 0 and len(book()["entries"]) == 1

    def undo(user):
        return client.post(
            url + "/undo",
            headers=bearer(user),
            json={"course": course["course"], "slot": last["slot"], "reason": "课程取消"},
        ).status_code

    assert undo(c) == undo(outsider) == 404
    with ThreadPoolExecutor(2) as pool:
        assert list(pool.map(undo, [a, b])) == [204, 204]
    saved = get(a)[0]["events"][0]
    assert saved["reason"] == "课程取消" and saved["corrected"] and saved["before"] == 0
    assert saved["byMe"] != get(b)[0]["events"][0]["byMe"]
    assert undo(a) == 204 and post(b, use(int(last["slot"][11:13]))) == 409
    assert get(a)[0]["events"][0] == saved and get(b)[0]["remaining"] == 1
    assert post(a, use(14)) == 204
    fix = {
        "card": card["card"],
        "operation": str(uuid4()),
        "reason": "核对原凭据",
        "before": 500,
        "after": 0,
    }

    def adjust(user, **change):
        return client.post(
            "/v1/me/cards/adjust", headers=bearer(user), json=fix | change
        ).status_code

    assert adjust(b) == 409 and adjust(a, reason="  ") == 422
    assert adjust(a) == adjust(a) == 204 and adjust(a, after=1) == 409
    assert adjust(a, operation=str(uuid4())) == 409
    shelf = client.get("/v1/me/cards", headers=bearer(a)).json()
    assert shelf["items"] == [card | {"amount": 0}] and len(shelf["adjustments"]) == 1
    assert not client.get("/v1/me/cards", headers=bearer(b)).json()["adjustments"]
    assert len(book()["entries"]) == 1 and book()["entries"][0]["cents"] == 120000
    with engine.begin() as conn:
        conn.execute(
            text("update partnerships set first_stopped=now() where invitation_id=:id"),
            {"id": relation},
        )
    assert not get(b) and post(a, first) == undo(a) == 404


def test_schedule(client, engine):
    a, b, c = bootstrap(client, engine, 8811)
    url = "/v1/me/cards/lessons"
    rel = client.get("/v1/expenses", headers=bearer(a)).json()["books"][0]["relation"]

    def post(user, path, **fields):
        return client.post(url + path, headers=bearer(user), json=fields).status_code

    def plans(user):
        return client.get(url + "/schedule", headers=bearer(user)).json()["slots"]

    assert post(a, "", operation=str(uuid4()), relation=rel, count=1, cents=100) == 204
    pack = client.get(url, headers=bearer(b)).json()["courses"][0]["course"]
    draft = {
        "course": pack,
        "title": "画画",
        "first": "2025-01-01 09:00",
        "end": "2025-01-15",
        "operation": str(uuid4()),
    }
    assert post(c, "/schedule", **draft) == 404
    assert post(a, "/schedule", **(draft | {"end": "2024-12-31"})) == 422
    assert post(a, "/schedule", **draft) == post(a, "/schedule", **draft) == 204
    assert len(plans(b)) == 3 and not plans(c)
    assert post(b, "/schedule", **(draft | {"operation": str(uuid4())})) == 409
    assert post(c, "/schedule", **(draft | {"course": ""})) == 204
    assert len(plans(c)) == 3 and len(plans(a)) == 3

    def act(user, i, action):
        return post(
            user,
            "/change",
            course=pack,
            slot=plans(user)[i]["slot"],
            action=action,
            operation=str(uuid4()),
        )

    assert act(a, 0, "on") == 204 and plans(a)[0]["alert"] and not plans(b)[0]["alert"]

    def use(i):
        return post(b, "/use", course=pack, slot=plans(b)[i]["slot"], operation=str(uuid4()))

    with ThreadPoolExecutor(2) as pool:
        f = pool.submit(use, 0)
        assert sorted([act(a, 0, "cancel"), f.result()]) == [204, 409]
    if plans(a)[0]["state"] == "attended":
        assert post(a, "/undo", course=pack, slot=draft["first"], reason="停课") == 204
    assert use(0) == 409
    assert act(a, 1, "attend") == use(1) == 204
    assert act(b, 2, "attend") == 409
    assert act(b, 2, "cancel") == 204 and use(2) == 409
    assert post(a, "/undo", course=pack, slot=plans(a)[1]["slot"], reason="停课") == 204
    assert act(a, 1, "attend") == 409
    assert post(a, "/schedule", **(draft | {"operation": str(uuid4())})) == 409
    assert post(a, "/schedule", **(draft | {"first": "2025-02-29 09:00"})) == 422
    assert post(a, "/schedule", **(draft | {"end": "2026-01-03"})) == 422
    assert post(a, "/schedule", **(draft | {"title": "另一门课"})) == 409
    assert (
        post(a, "/schedule", **(draft | {"operation": str(uuid4()), "first": "2024-12-25 09:00"}))
        == 409
    )
    assert len(plans(a)) == 3
    assert (
        post(
            a,
            "/schedule",
            **(
                draft
                | {"first": "2099-01-01 09:00", "end": "2099-01-01", "operation": str(uuid4())}
            ),
        )
        == 204
    )
    assert act(a, 3, "attend") == 422
    toggle = {
        "course": pack,
        "operation": str(uuid4()),
        "action": "on",
        "slot": plans(a)[3]["slot"],
    }
    assert post(a, "/change", **toggle) == act(a, 3, "off") == post(a, "/change", **toggle) == 204
    assert not plans(a)[3]["alert"]
    assert post(b, "/use", course=pack, operation=str(uuid4()), slot="2025-03-01 10:00") == 204
    assert post(a, "/undo", course=pack, slot="2025-03-01 10:00", reason="误扣") == 204
    assert (
        post(
            a,
            "/schedule",
            **(
                draft
                | {"first": "2025-03-01 10:00", "end": "2025-03-01", "operation": str(uuid4())}
            ),
        )
        == 409
    )
    with ThreadPoolExecutor(2) as pool:
        f = pool.submit(use, 3)
        assert act(a, 3, "cancel") == 204 and f.result() == 422
    with engine.begin() as conn:
        conn.execute(
            text("update partnerships set first_stopped=now() where invitation_id=:id"), {"id": rel}
        )
    assert not plans(a) and not plans(b) and len(plans(c)) == 3
    assert post(a, "/change", **toggle) == 404
