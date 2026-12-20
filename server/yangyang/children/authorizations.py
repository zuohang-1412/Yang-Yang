"""已生效的共同代管和复核中暂停的权限分开显示。"""

from datetime import datetime
from typing import Literal
from uuid import UUID

from fastapi import APIRouter
from sqlalchemy import func, select
from sqlalchemy.orm import aliased

from yangyang.identity.api import DB, Current
from yangyang.identity.models import Account, Person
from yangyang.identity.schema import Model, Problem

from .api import verified_guardians
from .models import ChildManager

router = APIRouter(prefix="/v1", responses={401: {"model": Problem}})


class ChildAuthorization(Model):
    authorization_ref: UUID
    child_name: str
    manager_name: str
    scope: Literal["joint_basic"]
    starts_at: datetime


class ChildAuthorizations(Model):
    items: list[ChildAuthorization]
    suspended: list[ChildAuthorization]


@router.get("/child-authorizations", operation_id="myChildAuthorizations")
def authorizations(current: Current, db: DB) -> ChildAuthorizations:
    actor = current[1]
    child, manager = aliased(Person), aliased(Person)
    now = func.statement_timestamp()
    verified = verified_guardians().subquery()
    subjects = select(verified.c.child_id).where(verified.c.account_id == actor.account_id)
    m = ChildManager
    rows = db.execute(
        select(child.nickname, manager.nickname, m.starts_at, m.authorization_ref, m.suspended_at)
        .select_from(m)
        .join(child, child.person_id == m.child_id)
        .join(manager, manager.account_id == m.account_id)
        .join(Account, Account.account_id == m.account_id)
        .where(
            Account.active,
            (child.account_id == actor.account_id) | m.child_id.in_(subjects),
            m.role == "joint",
            m.starts_at <= now,
            m.ends_at.is_(None) | (m.ends_at > now),
        )
        .order_by(m.starts_at.desc(), m.child_id, m.account_id)
    )
    result = ChildAuthorizations(items=[], suspended=[])
    for name, who, since, ref, suspended in rows:
        dest = result.suspended if suspended is not None else result.items
        dest.append(
            ChildAuthorization(
                authorization_ref=ref,
                child_name=name,
                manager_name=who,
                scope="joint_basic",
                starts_at=since,
            )
        )
    return result
