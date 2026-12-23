"""为两端代购验收建立虚构账本，限本机独立测试 schema。"""

import os
import sys
from uuid import uuid4

from fastapi.testclient import TestClient
from sqlalchemy import create_engine, text

from yangyang.config import Settings
from yangyang.main import create_app


def prepare(platform, revoke):
    if os.environ.get("YY_ENV") != "test":
        raise RuntimeError("仅限测试环境")
    engine = create_engine(Settings.local().database)
    with engine.connect() as conn:
        schema = conn.scalar(text("select current_schema()"))
        if not schema or not schema.startswith("yy145_"):
            raise RuntimeError("请先创建独立 yy145_ 开头的临时 schema 并指定 PGOPTIONS")
    with TestClient(create_app(engine=engine)) as client:
        setup(client, engine, platform, revoke)
    engine.dispose()


def setup(client, engine, platform, revoke):
    def request(user, path, body=None):
        headers = {"Authorization": "Bearer " + user["token"]} if user else {}
        response = client.request(
            "GET" if body is None else "POST", "/v1/" + path, headers=headers, json=body
        )
        response.raise_for_status()
        return response.json()

    def account(i, name):
        prefix = "1390014511" if platform == "android" else "1390014520"
        login = {
            "phone": prefix + str(i),
            "password": "fictional-integration-only",
            "device": platform,
        }
        if revoke:
            return request(None, "sessions", login)
        return request(None, "registrations", login | {"nickname": name})

    owner = account(0, "小禾")
    if revoke:
        guest = account(2, "家人")
        state = request(owner, "expenses")
        target = next(
            t for t in state["recipients"] if t["yangyangId"] == guest["profile"]["yangyangId"]
        )
        (share,) = state["shares"]
        if share["member"] != target["member"] or share["version"] % 2 == 0:
            raise RuntimeError("未找到指定的单笔授权")
        request(owner, "expenses/share", share | {"version": share["version"] + 1})
        if request(guest, "expenses/received")["received"]:
            raise RuntimeError("撤回后仍有代购")
        return
    peer = account(1, "阿远")
    invite = request(
        owner,
        "partner-invitations",
        {
            "yangyangId": peer["profile"]["yangyangId"],
            "requestId": str(uuid4()),
            "intent": "new_family",
        },
    )
    request(peer, "partner-invitations/accept", {"invitationId": invite["invitationId"]})
    family = request(owner, "families")["items"][0]
    for number in (2, 3):
        guest = account(number, "家人")
        with engine.begin() as conn:
            conn.execute(
                text("""insert into memberships(family_id,person_id,manages_roster)
                select :fid,person_id,false from people join accounts using(account_id)
                where public_id=:pid"""),
                {"fid": family["familyId"], "pid": guest["profile"]["yangyangId"]},
            )
    book = request(owner, "expenses")["books"][0]
    for label, cents in [("代购", 3456), ("私人账户", 7889)]:
        request(
            owner,
            "expenses",
            {
                "author": book["owner"],
                "relation": book["relation"],
                "operation": str(uuid4()),
                "label": label,
                "cents": cents,
                "ownPaid": cents,
                "peerPaid": 0,
                "beneficiary": "peer",
                "uses": [{"label": "私人用途", "cents": cents}],
            },
        )


if __name__ == "__main__":
    if (
        len(sys.argv) not in (2, 3)
        or sys.argv[1] not in ("ios", "android")
        or sys.argv[2:] not in ([], ["revoke"])
    ):
        raise SystemExit("python expense_fixture.py android|ios [revoke]")
    prepare(sys.argv[1], len(sys.argv) == 3)
