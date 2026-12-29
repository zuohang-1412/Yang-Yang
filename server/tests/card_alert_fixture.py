"""Disposable card wallets for the two simulator runs. Loopback only."""

import os
from uuid import uuid4

import uvicorn
from fastapi.testclient import TestClient

from yangyang.config import Settings
from yangyang.main import create_app

from .conftest import isolated_database
from .support import bearer
from .test_care_grants import bootstrap
from .test_invitations import register


def main():
    renewal = os.getenv("YY_RENEWAL_FIXTURE") == "1"
    calendar = os.getenv("YY_CALENDAR_FIXTURE") == "1"
    url = Settings.local().database
    if os.getenv("YY_ENV") != "test" or (url.host, url.port, url.database) != (
        "127.0.0.1",
        56330 if renewal else 56329 if calendar else 56328,
        "yangyang",
    ):
        raise RuntimeError("isolated test cluster required")
    with isolated_database() as db:
        app = create_app(engine=db)
        users = {}
        with TestClient(app) as client:
            for n in (8611, 8621):
                users[n] = bootstrap(client, db, n)[0]
                users[n + 4] = register(client, n + 4)
                if calendar or renewal:
                    headers = bearer(users[n])
                    book = client.get("/v1/expenses", headers=headers).json()["books"][0]
                    rows = [(202512, "虚构年刊", 24000), (202612, "虚构年刊", 24000)]
                    if renewal:
                        rows = [
                            (202612, "虚构月刊#甲##202611", 7300),
                            (202612, "虚构月刊#甲##202611", 7600),
                            (202612, "虚构月刊#乙##202611", 7400),
                            (202612, "虚构月刊#甲##202610", 7500),
                            (202512, "虚构月刊#甲##202511", 7100),
                        ]
                    for month, label, cents in rows:
                        client.post(
                            "/v1/expenses",
                            headers=headers,
                            json={
                                "author": book["owner"],
                                "relation": book["relation"],
                                "operation": str(uuid4()),
                                "label": label,
                                "month": month,
                                "cents": cents,
                                "ownPaid": cents,
                                "peerPaid": 0,
                                "beneficiary": "self",
                                "uses": [{"label": "阅读", "cents": cents}],
                            },
                        ).raise_for_status()
                for unit, amount, name in (("cent", 8000, "虚构蓝卡"), ("visit", 5, "虚构次卡")):
                    response = client.post(
                        "/v1/me/cards",
                        headers=bearer(users[n]),
                        json={
                            "card": str(uuid4()),
                            "name": name,
                            "merchant": "虚构商家",
                            "barcode": "",
                            "face": "",
                            "amount": amount,
                            "unit": unit,
                            "form": "实体",
                        },
                    )
                    response.raise_for_status()

        @app.get("/fixture/{number}")
        def fixture(number: int):
            return users[number]

        uvicorn.run(
            app,
            host="127.0.0.1",
            port=18330 if renewal else 18329 if calendar else 18328,
            access_log=False,
        )


if __name__ == "__main__":
    main()
