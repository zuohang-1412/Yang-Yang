"""在现有名单内只读核对一个或两个档案，不创建关系或合并人物。"""

from datetime import datetime
from typing import Literal
from uuid import UUID

from fastapi import APIRouter, HTTPException
from pydantic import Field, field_validator
from sqlalchemy import func, select
from sqlalchemy.orm import aliased

from yangyang.family.elder_models import ElderInvitation, ElderLink
from yangyang.family.models import Membership
from yangyang.family.relations import participant
from yangyang.identity.api import DB, Current
from yangyang.identity.models import Account, Person
from yangyang.identity.schema import Model, Problem

from .models import ChildManager, ChildOrigin, ParentLink
from .parents import valid_manager
from .registration import RosterCheck, latest_version, locked_family

router = APIRouter(prefix="/v1", responses={n: {"model": Problem} for n in (401, 404, 409, 422)})


class ChildSelection(Model):
    child_ref: UUID


class ProfileCheck(RosterCheck):
    children: list[ChildSelection] = Field(min_length=1, max_length=2)

    @field_validator("children")
    @classmethod
    def distinct(cls, items):
        if len({x.child_ref for x in items}) != len(items):
            raise ValueError("请选择不同的档案")
        return items


class RelationSource(Model):
    kind: Literal[
        "registration",
        "father",
        "mother",
        "maternal_grandmother",
        "maternal_grandfather",
        "paternal_grandmother",
        "paternal_grandfather",
    ]
    actor_nickname: str
    recorded_at: datetime


class CheckedChild(Model):
    child_ref: UUID
    nickname: str
    sources: list[RelationSource]


class ProfileReview(Model):
    items: list[CheckedChild]
    same_birthday: bool


def relation_sources(db, home, child, origin, creator):
    # 只核对已有家庭关系和建档署名。照护、个人备注、日记等不在查询范围内。
    sources = [
        RelationSource(kind="registration", actor_nickname=creator, recorded_at=origin.created_at)
    ]
    parents = (
        select(ParentLink.role, Person.nickname, ParentLink.confirmed_at)
        .select_from(ParentLink)
        .join(Person, Person.person_id == ParentLink.parent_id)
        .join(Account, Account.account_id == Person.account_id)
        .where(ParentLink.family_id == home, ParentLink.child_id == child, Account.active)
        .order_by(ParentLink.confirmed_at, ParentLink.parent_id)
    )
    elders = (
        select(ElderInvitation.role, Person.nickname, ElderLink.confirmed_at)
        .select_from(ElderLink)
        .join(ElderInvitation, ElderInvitation.invitation_id == ElderLink.invitation_id)
        .join(Person, Person.person_id == ElderLink.elder_id)
        .join(Account, Account.account_id == Person.account_id)
        .where(
            ElderLink.family_id == home,
            ElderLink.child_id == child,
            ElderInvitation.status == "accepted",
            ElderInvitation.family_id == home,
            ElderInvitation.child_id == child,
            ElderInvitation.recipient_id == Account.account_id,
            Account.active,
        )
        .order_by(ElderLink.confirmed_at, ElderLink.elder_id)
    )
    for query in (parents, elders):
        for kind, name, when in db.execute(query):
            sources.append(RelationSource(kind=kind, actor_nickname=name, recorded_at=when))
    return sources


@router.post("/child-profile-checks", operation_id="checkChildProfiles")
def check(body: ProfileCheck, current: Current, db: DB) -> ProfileReview:
    _, actor, person = current
    home = locked_family(db, actor, person, body.family_id)
    participant(db, person.person_id, body.family_id)
    latest_version(home, body)
    refs = [item.child_ref for item in body.children]
    creator = aliased(Person)
    rows = db.execute(
        select(Membership.member_ref, Person.nickname, ChildOrigin, creator.nickname)
        .select_from(Membership)
        .join(Person, Person.person_id == Membership.person_id)
        .join(ChildOrigin, ChildOrigin.child_id == Person.person_id)
        .join(creator, creator.account_id == ChildOrigin.created_by)
        .join(Account, Account.account_id == creator.account_id)
        .join(
            ParentLink,
            (ParentLink.family_id == home.family_id)
            & (ParentLink.child_id == Person.person_id)
            & (ParentLink.parent_id == creator.person_id),
        )
        .where(
            Membership.family_id == home.family_id,
            Membership.member_ref.in_(refs),
            Person.account_id.is_(None),
            Account.active,
        )
    )
    found = {ref: (name, entry, owner) for ref, name, entry, owner in rows}
    if len(found) != len(refs):
        raise HTTPException(404, "family_unavailable")
    result = []
    for ref in refs:
        name, entry, owner = found[ref]
        result.append(
            CheckedChild(
                child_ref=ref,
                nickname=name,
                sources=relation_sources(db, home.family_id, entry.child_id, entry, owner),
            )
        )
    # 仅两份档案均有本人有效代管且有已知日期时才给出同日提示。其余情况不作判断。
    same = False
    if len(refs) == 2:
        first, second = (found[ref][1] for ref in refs)
        managers = db.scalars(
            select(ChildManager)
            .where(
                ChildManager.account_id == actor.account_id,
                ChildManager.child_id.in_([first.child_id, second.child_id]),
            )
            .order_by(ChildManager.child_id)
            .with_for_update(read=True)
        ).all()
        now = db.scalar(select(func.clock_timestamp()))
        same = bool(
            len(managers) == 2
            and all(valid_manager(m, now) for m in managers)
            and first.birth_date
            and first.birth_date == second.birth_date
        )
    return ProfileReview(items=result, same_birthday=same)
