from base64 import b64encode
from concurrent.futures import ThreadPoolExecutor
from io import BytesIO
from uuid import uuid4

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
        assert client.get(url, headers=bearer(actor)).json() == {"items": [], "history": []}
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
