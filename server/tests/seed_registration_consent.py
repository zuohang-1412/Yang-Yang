"""在本机为一个专用虚构账号和指定家庭生成一次建档同意。"""

from argparse import ArgumentParser
from datetime import timedelta
from uuid import UUID, uuid4

from sqlalchemy import create_engine, func, select
from sqlalchemy.orm import Session

from yangyang.children.models import RegistrationConsent
from yangyang.config import Settings
from yangyang.family.models import Membership
from yangyang.identity.models import Account, Person


def seed(engine, public_id: str, family_id: UUID | None = None):
    with Session(engine) as db, db.begin():
        query = (
            select(Account.account_id, Membership.family_id)
            .select_from(Account)
            .join(Person, Person.account_id == Account.account_id)
            .join(Membership, Membership.person_id == Person.person_id)
            .where(Account.public_id == public_id, Account.active, Membership.manages_roster)
        )
        if family_id is not None:
            query = query.where(Membership.family_id == family_id)
        options = db.execute(query.with_for_update()).all()
        if len(options) != 1:
            raise ValueError("请核对虚构账号的家庭管理权限。多个家庭请指定 --family-id。")
        actor, home = options[0]
        now = db.scalar(select(func.clock_timestamp()))
        existing = db.scalar(
            select(RegistrationConsent).where(
                RegistrationConsent.account_id == actor,
                RegistrationConsent.family_id == home,
                RegistrationConsent.used_at.is_(None),
                RegistrationConsent.revoked_at.is_(None),
                RegistrationConsent.expires_at > now,
            )
        )
        if existing:
            raise ValueError("已有尚未使用的模拟建档同意。")
        db.add(
            RegistrationConsent(
                consent_id=uuid4(),
                account_id=actor,
                family_id=home,
                granted_at=now,
                expires_at=now + timedelta(minutes=30),
            )
        )


if __name__ == "__main__":
    parser = ArgumentParser(description=__doc__)
    parser.add_argument("account", help="虚构账号的秧秧 ID")
    parser.add_argument("--family-id", type=UUID)
    args = parser.parse_args()
    db = create_engine(Settings.local().database, hide_parameters=True)
    try:
        seed(db, args.account, args.family_id)
        print("本地模拟建档同意已就绪，30 分钟内限用一次。")
    finally:
        db.dispose()
