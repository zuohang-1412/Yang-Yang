"""为只有一对同名无账号孩子的独立测试家庭补入同一天的虚构生日。"""

from argparse import ArgumentParser
from datetime import date
from uuid import UUID

from sqlalchemy import create_engine, select
from sqlalchemy.orm import Session

from yangyang.children.models import ChildOrigin
from yangyang.config import Settings
from yangyang.family.models import Family, Membership
from yangyang.identity.models import Account, Person


def seed(engine, public_id: str, family_id: UUID):
    with Session(engine) as db, db.begin():
        actor = db.scalar(
            select(Account.account_id)
            .where(Account.public_id == public_id, Account.active)
            .with_for_update()
        )
        if not actor or not db.get(Family, family_id, with_for_update=True):
            raise ValueError("请核对虚构账号和测试家庭。")
        children = db.execute(
            select(ChildOrigin, Person.nickname)
            .join(Person, ChildOrigin.child_id == Person.person_id)
            .join(Membership, Membership.person_id == Person.person_id)
            .where(Membership.family_id == family_id, Person.account_id.is_(None))
            .with_for_update()
        ).all()
        if (
            len(children) != 2
            or len({name for _, name in children}) != 1
            or any(entry.created_by != actor or entry.birth_date for entry, _ in children)
        ):
            raise ValueError("只允许给同一账号建档、均未补充生日的两份同名测试档案添加样本。")
        for entry, _ in children:
            entry.birth_date = date(2026, 3, 1)


if __name__ == "__main__":
    parser = ArgumentParser(description=__doc__)
    parser.add_argument("account", help="测试账号的秧秧 ID")
    parser.add_argument("--family-id", type=UUID, required=True)
    args = parser.parse_args()
    engine = create_engine(Settings.local().database, hide_parameters=True)
    try:
        seed(engine, args.account, args.family_id)
        print("两份同名测试档案已设置同一虚构生日。")
    finally:
        engine.dispose()
