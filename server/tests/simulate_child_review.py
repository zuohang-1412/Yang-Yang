"""给本地虚构复核申请添加一步模拟处理。恢复前重新核对原授权。"""

from argparse import ArgumentParser
from uuid import UUID, uuid4

from sqlalchemy import create_engine, func, select
from sqlalchemy.orm import Session

from yangyang.children.models import (
    ChildManager,
    ChildReviewCase,
    ChildReviewEvent,
    JointReviewer,
    ParentInvitation,
)
from yangyang.children.parents import guardian_versions, valid_manager
from yangyang.config import Settings
from yangyang.identity.models import Account, Person


def resolve(db, case, outcome):
    kid, manager = case.child_id, case.manager_id
    db.get(Person, kid, with_for_update=True)
    grant = db.get(ChildManager, (kid, manager), with_for_update=True)
    if (
        not grant
        or grant.role != "joint"
        or grant.authorization_ref != case.authorization_ref
        or not grant.suspended_at
    ):
        raise ValueError("原授权已变化。")
    if outcome == "revoked":
        now = db.scalar(select(func.clock_timestamp()))
        if not grant.ends_at or grant.ends_at > now:
            grant.ends_at = now
    else:
        i = ParentInvitation
        invite = db.scalar(
            select(i)
            .where(
                i.child_id == kid,
                i.recipient_id == manager,
                i.kind == "joint_basic",
                i.status == "accepted",
                i.created_at <= grant.starts_at,
            )
            .order_by(i.created_at.desc())
            .limit(1)
        )
        if not invite or not invite.recipient_agreed_at:
            raise ValueError("未找到原确认记录。")
        reviewers = list(
            db.scalars(
                select(JointReviewer).where(JointReviewer.invitation_id == invite.invitation_id)
            )
        )
        versions = guardian_versions(db, kid)
        primary = db.get(ChildManager, (kid, invite.sender_id), with_for_update=True)
        active = set(
            db.scalars(
                select(Account.account_id)
                .where(Account.active, Account.account_id.in_([manager, invite.sender_id]))
                .with_for_update()
            )
        )
        now = db.scalar(select(func.clock_timestamp()))
        if (
            len(active) != 2
            or not valid_manager(primary, now)
            or primary.role != "primary"
            or not versions
            or not all(r.approved for r in reviewers)
            or versions != {r.account_id: r.version for r in reviewers}
            or (grant.ends_at and grant.ends_at <= now)
        ):
            raise ValueError("原授权或监护资格已变化，不能恢复。")
        grant.authorization_ref = uuid4()
    grant.suspended_at = None


def advance(engine, ref: UUID, version: int, outcome: str):
    with Session(engine) as db, db.begin():
        case = db.get(ChildReviewCase, ref, with_for_update=True)
        e = ChildReviewEvent
        last = db.scalar(select(e).where(e.case_id == ref).order_by(e.version.desc()).limit(1))
        final = ("restored", "revoked") if case and case.reason == "withdrawal" else ("closed",)
        allowed = {
            "submitted": ("needs_info", "returned", *final),
            "supplemented": ("returned", *final),
            "returned": final,
            "appealed": final,
        }
        if (
            not case
            or not last
            or last.version != version
            or outcome not in allowed.get(last.status, ())
        ):
            raise ValueError("请核对模拟申请、当前步骤与版本。")
        if outcome in final:
            if case.reason == "withdrawal":
                resolve(db, case, outcome)
            case.closed_at = func.clock_timestamp()
        db.add(e(case_id=ref, version=version + 1, status=outcome))


if __name__ == "__main__":
    parser = ArgumentParser(description=__doc__)
    parser.add_argument("case", type=UUID)
    parser.add_argument("version", type=int)
    parser.add_argument(
        "outcome", choices=["needs_info", "returned", "closed", "restored", "revoked"]
    )
    args = parser.parse_args()
    engine = create_engine(Settings.local().database, hide_parameters=True)
    try:
        advance(engine, args.case, args.version, args.outcome)
        print("已添加模拟复核步骤。")
    finally:
        engine.dispose()
