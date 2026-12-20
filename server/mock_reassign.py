"""仅本地模拟运营商标记已发过模拟短信的虚构号码被重新分配。"""

import argparse

from fastapi import Request
from sqlalchemy import delete, select

from yangyang.identity.api import digest
from yangyang.identity.models import Account, Challenge, DeviceSession
from yangyang.identity.schema import PhoneRequest
from yangyang.main import create_app


def reassign(app, phone):
    request = Request({"type": "http", "app": app})
    key = digest(request, "phone", PhoneRequest(phone=phone).phone)
    with app.state.sessions.begin() as db:
        row = db.get(Challenge, key, with_for_update=True)
        if not row:
            raise ValueError("仅允许已发过模拟短信的号码")
        row.reassigned = True
        account = db.scalar(select(Account).where(Account.phone_key == key).with_for_update())
        if account:
            db.execute(delete(DeviceSession).where(DeviceSession.account_id == account.account_id))


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("phone")
    reassign(create_app(), parser.parse_args().phone)
