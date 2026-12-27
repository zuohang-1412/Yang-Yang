from typing import Literal
from uuid import UUID

from sqlalchemy import func, select
from sqlalchemy.orm import Session, aliased

from yangyang.family.elder_models import ElderInvitation, ElderLink, invitation_tail
from yangyang.family.models import Family, Membership
from yangyang.identity.models import Account, Person
from yangyang.identity.schema import Model, Profile

from .age_mode import age_mode, completed_years
from .guardian_reviews import reviewable_ids
from .models import ChildManager, ChildOrigin, HomeJoin, ParentInvitation, ParentLink
from .parents import ParentNotice, Role, can_start_joint, guardian_versions, valid_manager


class ConfirmedParent(Model):
    nickname: str
    role: Role


class LinkedElder(Model):
    profile: Profile
    role: str
    invitation_tail: str


def elders_by_child(db: Session, family_id: UUID):
    rows = db.execute(
        select(
            ElderLink.child_id,
            ElderInvitation.role,
            ElderLink.invitation_id,
            Person.nickname,
            Account.public_id,
        )
        .select_from(ElderLink)
        .join(ElderInvitation, ElderInvitation.invitation_id == ElderLink.invitation_id)
        .join(Person, Person.person_id == ElderLink.elder_id)
        .join(Account, Account.account_id == Person.account_id)
        .where(
            ElderLink.family_id == family_id,
            ElderInvitation.family_id == family_id,
            ElderInvitation.child_id == ElderLink.child_id,
            ElderInvitation.recipient_id == Account.account_id,
            ElderInvitation.status == "accepted",
            Account.active,
        )
        .order_by(ElderLink.confirmed_at, ElderLink.elder_id)
    )
    result: dict[UUID, list[LinkedElder]] = {}
    for child_id, role, invitation, name, public_id in rows:
        result.setdefault(child_id, []).append(
            LinkedElder(
                profile=Profile(nickname=name, yangyang_id=public_id),
                role=role,
                invitation_tail=invitation_tail(invitation),
            )
        )
    return result


class PendingElderInvitation(Model):
    invitation_id: UUID


class ChildSummary(Model):
    age_mode: str = ""
    shared_target: str = ""
    child_ref: UUID
    nickname: str
    parent_nickname: str
    parent_role: Literal["mother", "father", "member", "account_member"]
    other_parents: list[ConfirmedParent]
    parent_contacts: list[Profile]
    linked_elders: list[LinkedElder]
    pending_elder_invitations: list[PendingElderInvitation]
    can_invite_elder: bool
    can_invite_parent: bool
    can_invite_joint: bool
    joint_needs_verification: bool = False
    parent_invitations: list[ParentNotice]


def children_for(db: Session, home: Family, me: Profile, *, trusted=False):
    child, parent = aliased(Person), aliased(Person)
    primary, joint = aliased(ChildManager), aliased(ChildManager)
    other, adult = aliased(ParentLink), aliased(Person)
    pending = ParentInvitation
    viewer = aliased(Account)
    contact, identity = aliased(Person), aliased(Account)
    can_invite_elder = (
        db.scalar(
            select(Membership.manages_roster)
            .join(Person)
            .join(Account)
            .where(Membership.family_id == home.family_id, Account.public_id == me.yangyang_id)
        )
        is True
    )
    stmt = (
        select(
            child.person_id,
            child.nickname,
            Membership.member_ref,
            parent.nickname,
            ParentLink.role,
            primary,
            adult.nickname,
            other.role,
            joint,
            pending,
            viewer.account_id,
            identity.public_id,
            contact.nickname,
            completed_years(ChildOrigin.birth_date),
            func.statement_timestamp(),
        )
        .select_from(ParentLink)
        .join(child, child.person_id == ParentLink.child_id)
        .join(parent, parent.person_id == ParentLink.parent_id)
        .join(ChildOrigin, ChildOrigin.child_id == child.person_id)
        .join(
            Membership,
            (Membership.person_id == child.person_id) & (Membership.family_id == home.family_id),
        )
        .join(viewer, viewer.public_id == me.yangyang_id)
        .outerjoin(
            primary,
            (primary.child_id == child.person_id) & (primary.account_id == parent.account_id),
        )
        .outerjoin(
            other,
            (other.child_id == child.person_id)
            & (other.family_id == home.family_id)
            & (other.parent_id != parent.person_id),
        )
        .outerjoin(adult, adult.person_id == other.parent_id)
        .outerjoin(
            joint, (joint.child_id == child.person_id) & (joint.account_id == adult.account_id)
        )
        .outerjoin(
            pending,
            (pending.child_id == child.person_id)
            & (pending.family_id == home.family_id)
            & (pending.status == "pending")
            & (pending.expires_at > func.statement_timestamp())
            & (
                (pending.sender_id == viewer.account_id)
                | (pending.recipient_id == viewer.account_id)
            ),
        )
        .outerjoin(
            identity,
            (identity.account_id == func.coalesce(adult.account_id, pending.recipient_id))
            & identity.active,
        )
        .outerjoin(contact, contact.account_id == identity.account_id)
        .where(ParentLink.family_id == home.family_id, ChildOrigin.created_by == parent.account_id)
        .order_by(ChildOrigin.created_at, child.person_id)
    )
    elders = elders_by_child(db, home.family_id)
    # 仅发送人能将自己的待确认邀请与档案对应，不向收件人暴露本家其他孩子。
    sent: dict[UUID, list[PendingElderInvitation]] = {}
    for child_id, invitation_id in db.execute(
        select(ElderInvitation.child_id, ElderInvitation.invitation_id)
        .join(Account, Account.account_id == ElderInvitation.sender_id)
        .where(
            ElderInvitation.family_id == home.family_id,
            Account.public_id == me.yangyang_id,
            ElderInvitation.status == "pending",
            ElderInvitation.expires_at > func.statement_timestamp(),
        )
        .order_by(ElderInvitation.invitation_id)
    ):
        sent.setdefault(child_id, []).append(PendingElderInvitation(invitation_id=invitation_id))
    result = []
    reviewable = None
    for (
        child_id,
        name,
        ref,
        owner,
        role,
        manager,
        second,
        relation,
        co,
        invite,
        viewer_id,
        public_id,
        contact_name,
        years,
        now,
    ) in db.execute(stmt):
        can_send = (
            not invite
            and valid_manager(manager, now)
            and manager.account_id == viewer_id
            and manager.role == "primary"
        )
        joint_eligible = can_send and bool(relation and public_id) and can_start_joint(co, now)
        notices = []
        if invite:
            if invite.kind == "joint_basic" and reviewable is None:
                reviewable = reviewable_ids(db, viewer_id)
            notices.append(
                ParentNotice(
                    invitation_id=invite.invitation_id,
                    kind=invite.kind,
                    direction="sent" if invite.sender_id == viewer_id else "received",
                    expires_at=invite.expires_at,
                    recipient_agreed=invite.recipient_agreed_at is not None,
                    can_review=reviewable is not None and invite.invitation_id in reviewable,
                )
            )
        active = next(
            (
                m
                for m in (manager, co)
                if trusted and valid_manager(m, now) and m.account_id == viewer_id
            ),
            None,
        )
        mode = age_mode(years) if active else ""
        result.append(
            ChildSummary(
                child_ref=ref,
                age_mode=mode,
                shared_target=f"{home.family_id}/{ref}/{active.authorization_ref}"
                if mode == "shared"
                else "",
                nickname=name,
                parent_nickname=owner,
                parent_role=role,
                other_parents=[ConfirmedParent(nickname=second, role=relation)] if relation else [],
                parent_contacts=[Profile(yangyang_id=public_id, nickname=contact_name)]
                if public_id and can_invite_elder and manager and manager.account_id == viewer_id
                else [],
                linked_elders=elders.get(child_id, []),
                pending_elder_invitations=sent.get(child_id, []),
                can_invite_elder=can_invite_elder,
                can_invite_parent=can_send and not relation,
                can_invite_joint=joint_eligible,
                joint_needs_verification=joint_eligible
                and not guardian_versions(db, child_id, lock=False),
                parent_invitations=notices,
            )
        )
    # 跨家成员没有本家的亲属关系，不能投射原家的家长或授权。
    for person, member in db.execute(
        select(Person, Membership)
        .join(Membership, Membership.person_id == Person.person_id)
        .join(
            HomeJoin,
            (HomeJoin.child_id == Person.person_id) & (HomeJoin.family_id == Membership.family_id),
        )
        .where(HomeJoin.status == "joined", Membership.family_id == home.family_id)
        .order_by(Membership.joined_at)
    ):
        result.append(
            ChildSummary(
                child_ref=member.member_ref,
                nickname=person.nickname,
                parent_nickname="",
                parent_role="account_member" if person.account_id else "member",
                other_parents=[],
                parent_contacts=[],
                linked_elders=[],
                pending_elder_invitations=[],
                can_invite_elder=False,
                can_invite_parent=False,
                can_invite_joint=False,
                parent_invitations=[],
            )
        )
    return result
