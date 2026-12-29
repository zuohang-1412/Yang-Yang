from typing import Literal
from uuid import UUID

from fastapi import HTTPException
from sqlalchemy import func, select
from sqlalchemy.orm import Session, aliased

from yangyang.children.models import ChildManager, ChildOrigin, ParentLink
from yangyang.family.elder_models import ElderInvitation, ElderLink
from yangyang.family.models import Family, Membership
from yangyang.identity.models import Account, Person

from .models import CareGrant


def eligible(sender_id: UUID):
    """本阶段只给实际代管本家孩子的主要代管人列出该孩子已确认的长辈。"""
    return confirmed_elders(sender_id).where(ElderLink.basic_enabled)


def confirmed_elders(sender_id: UUID):
    """只核对关系，不授予照护权限。"""
    child, elder, parent = aliased(Person), aliased(Person), aliased(Person)
    manager_account = aliased(Account)
    target, member = aliased(Membership), aliased(Membership)
    now = func.clock_timestamp()
    return (
        select(
            Family.family_id,
            Family.name.label("family_name"),
            Family.roster_version,
            child.person_id.label("child_id"),
            target.member_ref.label("child_ref"),
            child.nickname.label("child_name"),
            elder.person_id.label("elder_id"),
            member.member_ref.label("recipient_ref"),
            elder.nickname.label("recipient_name"),
            elder.account_id.label("recipient_id"),
            Account.public_id.label("yangyang_id"),
            parent.nickname.label("sender_name"),
            ElderInvitation.role,
            ElderLink.invitation_id,
        )
        .select_from(ElderLink)
        .join(Family, Family.family_id == ElderLink.family_id)
        .join(
            ElderInvitation,
            (ElderLink.invitation_id == ElderInvitation.invitation_id)
            & (ElderLink.family_id == ElderInvitation.family_id)
            & (ElderLink.child_id == ElderInvitation.child_id),
        )
        .join(child, child.person_id == ElderLink.child_id)
        .join(ChildOrigin, ChildOrigin.child_id == child.person_id)
        .join(elder, elder.person_id == ElderLink.elder_id)
        .join(Account, Account.account_id == elder.account_id)
        .join(
            target, (target.family_id == Family.family_id) & (target.person_id == child.person_id)
        )
        .join(
            member, (member.family_id == Family.family_id) & (member.person_id == elder.person_id)
        )
        .join(
            ChildManager,
            (ChildManager.child_id == child.person_id) & (ChildManager.account_id == sender_id),
        )
        .join(parent, parent.account_id == ChildManager.account_id)
        .join(manager_account, manager_account.account_id == parent.account_id)
        .join(
            ParentLink,
            (ParentLink.family_id == Family.family_id)
            & (ParentLink.child_id == child.person_id)
            & (ParentLink.parent_id == parent.person_id),
        )
        .where(
            ElderInvitation.status == "accepted",
            ElderInvitation.recipient_id == elder.account_id,
            Account.active,
            manager_account.active,
            elder.account_id != sender_id,
            child.account_id.is_(None),
            ChildManager.role == "primary",
            ChildManager.suspended_at.is_(None),
            ChildOrigin.birth_date.is_(None) | (ChildOrigin.birth_date <= func.current_date()),
            ChildManager.starts_at <= now,
            (ChildManager.ends_at.is_(None) | (ChildManager.ends_at > now)),
        )
        .order_by(
            Family.created_at,
            Family.family_id,
            target.joined_at,
            target.member_ref,
            member.joined_at,
            member.member_ref,
        )
    )


def lock_scope(db: Session, sender: UUID, recipient: UUID, family_id: UUID):
    accounts = db.scalars(
        select(Account.account_id)
        .where(Account.account_id.in_([sender, recipient]), Account.active)
        .order_by(Account.account_id)
        .with_for_update()
    ).all()
    if len(accounts) != 2:
        raise HTTPException(409, "care_unavailable")
    if not db.get(Family, family_id, with_for_update=True):
        raise HTTPException(404, "care_unavailable")
    return (
        eligible(sender)
        .where(Family.family_id == family_id, ElderInvitation.recipient_id == recipient)
        .with_for_update(of=[ChildManager, ParentLink, ElderLink, ElderInvitation])
    )


def current_grant(
    db: Session, grant_id: UUID, actor: UUID, *, side: Literal["sender", "recipient", "either"]
):
    permission = {
        "recipient": CareGrant.recipient_id == actor,
        "sender": CareGrant.sender_id == actor,
        "either": (CareGrant.sender_id == actor) | (CareGrant.recipient_id == actor),
    }[side]
    ids = db.execute(
        select(CareGrant.sender_id, CareGrant.recipient_id, CareGrant.family_id).where(
            CareGrant.grant_id == grant_id, permission
        )
    ).one_or_none()
    if not ids:
        raise HTTPException(404, "care_unavailable")
    scope = lock_scope(db, *ids)
    grant = db.get(CareGrant, grant_id, with_for_update=True)
    source = (
        temporary_source(db, grant, lock=True)
        if grant.manager_ref
        else db.execute(
            scope.where(
                ElderLink.child_id == grant.child_id,
                ElderLink.elder_id == grant.elder_id,
                ElderLink.invitation_id == grant.link_invitation_id,
            )
        ).one_or_none()
    )
    now = db.scalar(select(func.clock_timestamp()))
    if not source:
        raise HTTPException(409, "care_unavailable")
    if now >= grant.ends_at:
        raise HTTPException(409, "care_expired")
    return grant, source, now


def temporary_scope(sender, recipient, family, *, lock=False):
    parent, worker = aliased(Person), aliased(Person)
    query = (
        select(
            Family.family_id,
            Family.name.label("family_name"),
            Family.roster_version,
            Person.person_id.label("child_id"),
            Person.nickname.label("child_name"),
            Membership.member_ref.label("child_ref"),
            ChildManager.authorization_ref,
            parent.nickname.label("sender_name"),
            worker.nickname.label("recipient_name"),
            worker.person_id.label("elder_id"),
            Account.public_id,
        )
        .select_from(Family)
        .join(Membership, Membership.family_id == Family.family_id)
        .join(Person, Person.person_id == Membership.person_id)
        .join(ChildOrigin, ChildOrigin.child_id == Person.person_id)
        .join(ChildManager, ChildManager.child_id == Person.person_id)
        .join(parent, parent.account_id == ChildManager.account_id)
        .join(
            ParentLink,
            (ParentLink.family_id == Family.family_id)
            & (ParentLink.child_id == Person.person_id)
            & (ParentLink.parent_id == parent.person_id),
        )
        .join(Account, Account.account_id == recipient)
        .join(worker, worker.account_id == Account.account_id)
        .where(
            Family.family_id == family,
            Account.active,
            Person.account_id.is_(None),
            ChildOrigin.birth_date.is_(None) | (ChildOrigin.birth_date <= func.current_date()),
            ChildManager.account_id == sender,
            ChildManager.role == "primary",
            ChildManager.suspended_at.is_(None),
            ChildManager.starts_at <= func.clock_timestamp(),
            ChildManager.ends_at.is_(None) | (ChildManager.ends_at > func.clock_timestamp()),
            select(Account.account_id)
            .where(Account.account_id == sender, Account.active)
            .correlate(None)
            .exists(),
            ~select(Membership.member_ref)
            .where(Membership.family_id == family, Membership.person_id == worker.person_id)
            .correlate(worker)
            .exists(),
        )
    )
    return query.with_for_update(of=[ChildManager, ParentLink]) if lock else query


def temporary_source(db, grant, *, lock=False):
    return db.execute(
        temporary_scope(grant.sender_id, grant.recipient_id, grant.family_id, lock=lock).where(
            Person.person_id == grant.child_id, ChildManager.authorization_ref == grant.manager_ref
        )
    ).one_or_none()
