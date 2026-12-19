"""仅向本地模拟库新建两份虚构档案。不为已有孩子修改任何资格。"""

from argparse import ArgumentParser

from sqlalchemy import create_engine, func, select
from sqlalchemy.orm import Session

from yangyang.children.models import ChildManager, ChildOrigin, GuardianVerification
from yangyang.config import Settings
from yangyang.identity.models import Account, Person


def seed(engine, first: str, second: str) -> None:
    with Session(engine) as db, db.begin():
        accounts = db.scalars(
            select(Account)
            .where(Account.public_id.in_([first, second]), Account.active)
            .order_by(Account.account_id)
            .with_for_update()
        ).all()
        ids = {a.public_id: a.account_id for a in accounts}
        if len(ids) != 2:
            raise ValueError("请指定两个不同的已注册模拟账号。")
        for model in (ChildManager, GuardianVerification):
            if db.scalar(select(model.child_id).where(model.account_id.in_(ids.values())).limit(1)):
                raise ValueError("请使用尚未关联监护或代管记录的模拟账号。")
        for name, manager, guardian in (("豆豆", first, second), ("暖暖", second, first)):
            child = Person(nickname=name)
            db.add(child)
            db.flush()
            db.add(ChildOrigin(child_id=child.person_id, created_by=ids[manager]))
            db.add(ChildManager(child_id=child.person_id, account_id=ids[manager], role="primary"))
            db.add(
                GuardianVerification(
                    child_id=child.person_id,
                    account_id=ids[guardian],
                    state="verified",
                    verified_at=func.now(),
                )
            )


if __name__ == "__main__":
    parser = ArgumentParser(description=__doc__)
    parser.add_argument("first", help="第一个虚构账号的秧秧 ID")
    parser.add_argument("second", help="第二个虚构账号的秧秧 ID")
    args = parser.parse_args()
    local = create_engine(Settings.local().database, hide_parameters=True)
    try:
        seed(local, args.first, args.second)
        print("已新建豆豆、暖暖的模拟监护与代管记录。")
    finally:
        local.dispose()
