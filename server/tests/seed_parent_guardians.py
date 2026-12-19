"""仅用于本地虚构家庭，给一次已确认的亲子邀请双方添加模拟监护资格。不会替任何一方同意。"""

from argparse import ArgumentParser
from uuid import UUID

from sqlalchemy import create_engine, func, select
from sqlalchemy.orm import Session

from yangyang.children.models import GuardianVerification, ParentInvitation
from yangyang.config import Settings
from yangyang.identity.models import Person


def seed(engine, ref: UUID):
    with Session(engine) as db, db.begin():
        invitation = db.get(ParentInvitation, ref, with_for_update=True)
        if not invitation or invitation.kind != "parent" or invitation.status != "accepted":
            raise ValueError("请指定已经由另一位家长确认的亲子邀请。")
        kid = invitation.child_id
        db.get(Person, kid, with_for_update=True)
        if db.scalar(select(GuardianVerification).where(GuardianVerification.child_id == kid)):
            raise ValueError("孩子已有资格记录，请换用未核验的虚构家庭。")
        for account in (invitation.sender_id, invitation.recipient_id):
            db.add(
                GuardianVerification(
                    child_id=kid,
                    account_id=account,
                    state="verified",
                    version=1,
                    verified_at=func.clock_timestamp(),
                )
            )


if __name__ == "__main__":
    parser = ArgumentParser(description=__doc__)
    parser.add_argument("invitation", type=UUID, help="已确认的虚构亲子邀请号")
    args = parser.parse_args()
    db = create_engine(Settings.local().database, hide_parameters=True)
    try:
        seed(db, args.invitation)
        print("本地两份模拟资格已准备好。共同代管仍需另行邀请和逐人同意。")
    finally:
        db.dispose()
