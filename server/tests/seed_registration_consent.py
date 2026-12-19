"""在本机为一个专用虚构账号和指定家庭生成一次建档同意。"""

from argparse import ArgumentParser
from datetime import timedelta
from uuid import UUID, uuid4

from sqlalchemy import create_engine, func, select
from sqlalchemy.orm import Session

from yangyang.children.models import RegistrationConsent, SoloStart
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


def seed_solo(engine, public_id):
    with Session(engine) as db, db.begin():
        actor = db.scalar(
            select(Account.account_id)
            .where(Account.public_id == public_id, Account.active)
            .with_for_update()
        )
        if not actor or db.scalar(
            select(Membership.family_id)
            .join(Person)
            .where(Person.account_id == actor, Membership.manages_roster)
        ):
            raise ValueError("请使用尚未建家的虚构账号。")
        now = db.scalar(select(func.clock_timestamp()))
        if db.scalar(
            select(SoloStart.consent_id).where(
                SoloStart.account_id == actor,
                SoloStart.revoked_at.is_(None),
                SoloStart.family_id.is_(None),
                SoloStart.expires_at > now,
            )
        ):
            raise ValueError("已有尚未使用的模拟建家同意。")
        db.add(
            SoloStart(
                consent_id=uuid4(),
                account_id=actor,
                granted_at=now,
                expires_at=now + timedelta(minutes=30),
            )
        )


if __name__ == "__main__":
    parser = ArgumentParser(description=__doc__)
    parser.add_argument("account", help="虚构账号的秧秧 ID")
    target = parser.add_mutually_exclusive_group()
    target.add_argument("--family-id", type=UUID)
    target.add_argument("--solo", action="store_true", help="首次从个人空间建家并添加孩子")
    args = parser.parse_args()
    db = create_engine(Settings.local().database, hide_parameters=True)
    try:
        if args.solo:
            seed_solo(db, args.account)
        else:
            seed(db, args.account, args.family_id)
        print("本地模拟建档同意已就绪，30 分钟内限用一次。")
    finally:
        db.dispose()
