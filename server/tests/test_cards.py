from base64 import b64encode
from concurrent.futures import ThreadPoolExecutor
from io import BytesIO
from uuid import uuid4

import pytest
from PIL import Image
from sqlalchemy import text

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
