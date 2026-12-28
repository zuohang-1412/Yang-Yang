from fastapi import HTTPException
from sqlalchemy import func, or_, select

from .age_mode import completed_years
from .models import ChildManager, ChildOrigin, ParentLink


def independent_adults(db, *people):
    # 普通模拟成人没有儿童来源。独立管理不能替代成年核验。
    ids = sorted(p.person_id for p in people)
    origins = db.scalars(
        select(ChildOrigin)
        .where(ChildOrigin.child_id.in_(ids))
        .order_by(ChildOrigin.child_id)
        .with_for_update()
        .execution_options(populate_existing=True)
    )
    remaining = set(ids)
    for origin in origins:
        remaining.discard(origin.child_id)
        if (
            not origin.birth_date
            or db.scalar(select(completed_years(origin.birth_date))) < 18
            or (origin.transfer or {}).get("state") != "done"
        ):
            return False
    if remaining and db.scalar(select(ParentLink).where(ParentLink.child_id.in_(remaining))):
        return False
    return not db.scalar(
        select(ChildManager).where(
            ChildManager.child_id.in_(ids),
            or_(ChildManager.ends_at.is_(None), ChildManager.ends_at > func.clock_timestamp()),
        )
    )


def require_new_home(db, *people):
    if not independent_adults(db, *people):
        raise HTTPException(409, "partner_unavailable")
