from typing import Literal
from uuid import UUID

from fastapi import APIRouter
from sqlalchemy import case, func, literal, or_, select, union_all
from sqlalchemy.orm import aliased

from yangyang.identity.api import DB, Current
from yangyang.identity.models import Account, Person
from yangyang.identity.schema import Model, Problem

from .models import ChildManager, GuardianVerification

router = APIRouter(prefix="/v1", responses={401: {"model": Problem}})


class GuardianSummary(Model):
    nickname: str
    is_me: bool


class ManagerSummary(Model):
    nickname: str
    is_me: bool
    role: Literal["primary", "joint"]


class ChildRoles(Model):
    child_name: str
    can_confirm_as_guardian: bool
    guardians: list[GuardianSummary]
    managers: list[ManagerSummary]


class ChildRoleList(Model):
    items: list[ChildRoles]


def verified_guardians():
    """仅核验有效且账号在用的人可代表自己参与确认。"""
    now = func.statement_timestamp()
    g = GuardianVerification
    return (
        select(g.child_id, g.account_id, g.version)
        .join(Account, Account.account_id == g.account_id)
        .where(
            Account.active,
            g.state == "verified",
            g.verified_at <= now,
            or_(g.valid_until.is_(None), g.valid_until > now),
        )
    )


def visible_roles(account_id: UUID, person_id: UUID):
    # 读取资格、代管及可见范围使用同一快照。名单管理和伴侣身份不参与授权。
    now = func.statement_timestamp()
    valid = verified_guardians().subquery()
    m = ChildManager
    roles = union_all(
        select(valid.c.child_id, valid.c.account_id, literal("guardian").label("role")),
        select(m.child_id, m.account_id, m.role)
        .join(Account, Account.account_id == m.account_id)
        .where(
            Account.active,
            m.suspended_at.is_(None),
            m.starts_at <= now,
            or_(m.ends_at.is_(None), m.ends_at > now),
        ),
    ).cte()
    permitted = select(roles.c.child_id).where(roles.c.account_id == account_id)
    child, adult = aliased(Person), aliased(Person)
    return (
        select(child.person_id, child.nickname, roles.c.account_id, adult.nickname, roles.c.role)
        .select_from(roles)
        .join(child, child.person_id == roles.c.child_id)
        .join(adult, adult.account_id == roles.c.account_id)
        .where(or_(child.person_id == person_id, child.person_id.in_(permitted)))
        .order_by(
            child.nickname,
            child.person_id,
            case((roles.c.role == "primary", 0), else_=1),
            adult.nickname,
            roles.c.account_id,
        )
    )


@router.get("/child-roles", operation_id="myChildRoles")
def child_roles(current: Current, db: DB) -> ChildRoleList:
    _, viewer, person = current
    records: dict[UUID, ChildRoles] = {}
    for kid, name, account_id, nickname, role in db.execute(
        visible_roles(viewer.account_id, person.person_id)
    ):
        if kid not in records:
            records[kid] = ChildRoles(
                child_name=name, can_confirm_as_guardian=False, guardians=[], managers=[]
            )
        record = records[kid]
        me = account_id == viewer.account_id
        if role == "guardian":
            record.guardians.append(GuardianSummary(nickname=nickname, is_me=me))
            if me:
                record.can_confirm_as_guardian = True
        else:
            record.managers.append(ManagerSummary(nickname=nickname, is_me=me, role=role))
    return ChildRoleList(items=list(records.values()))
