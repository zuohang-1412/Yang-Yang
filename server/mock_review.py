"""仅在本地模拟复核员已独立核验本人后签发。"""

import argparse
import secrets
from datetime import timedelta
from uuid import uuid4

from fastapi import Request
from sqlalchemy import func, select

from yangyang.identity.api import digest
from yangyang.identity.models import Account, Challenge
from yangyang.main import create_app


def approve(app, public_id, device):
    if device != "independent":
        raise ValueError("仅用于独立管理档案核验")
    request = Request({"type": "http", "app": app})
    with app.state.sessions.begin() as db:
        if not db.scalar(
            select(Account).where(Account.public_id == public_id, Account.active).with_for_update()
        ):
            raise ValueError("无可复核账号")
        now = db.scalar(select(func.clock_timestamp()))
        receipt = secrets.token_hex(12)
        db.merge(
            Challenge(
                phone_key=digest(request, "review", public_id),
                challenge_id=uuid4(),
                code_key=digest(request, "receipt", f"{device}:{receipt}"),
                attempts=0,
                retry_at=now,
                expires_at=now + timedelta(minutes=5),
            )
        )
        return receipt


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("public_id")
    parser.add_argument("device", choices=["independent"])
    args = parser.parse_args()
    print(approve(create_app(), args.public_id, args.device))
