"""仅供本地数据库操作者逐条模拟已核验的合影授权，不接入 HTTP。"""

import argparse
from uuid import UUID

from sqlalchemy import select

from yangyang.family.content import GUARDED, Selection
from yangyang.family.models import Family, Membership
from yangyang.main import create_app


def record(db, item, person, key, approved):
    if person not in ("甲", "乙") or key not in GUARDED or item.asset != "group":
        raise ValueError("无效的合影授权")
    db.get(Family, item.family_id, with_for_update=True)
    members = {
        m.member_ref: m
        for m in db.scalars(
            select(Membership)
            .where(
                Membership.family_id == item.family_id,
                Membership.member_ref.in_([item.creator, item.recipient]),
            )
            .order_by(Membership.member_ref)
            .with_for_update()
        )
    }
    if len(members) != 2:
        raise ValueError("成员不匹配")
    owner = members[item.creator]
    data = owner.sample.get("group", {}).copy()
    ref = str(item.recipient)
    approvals = set(data.get("approvals:" + ref, []))
    if approved:
        approvals.add(person + key)
    else:
        approvals.discard(person + key)
        data[ref] = sorted(set(data.get(ref, [])) - {key})
    data["approvals:" + ref] = sorted(approvals)
    owner.sample = owner.sample | {"group": data}


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    for field in ("family", "creator", "recipient"):
        parser.add_argument(field, type=UUID)
    parser.add_argument("person", choices=["甲", "乙"])
    parser.add_argument("key", choices=sorted(GUARDED))
    parser.add_argument("decision", choices=["approve", "withdraw"])
    args = parser.parse_args()
    with create_app().state.sessions.begin() as db:
        record(
            db,
            Selection(
                family_id=args.family, creator=args.creator, recipient=args.recipient, asset="group"
            ),
            args.person,
            args.key,
            args.decision == "approve",
        )
