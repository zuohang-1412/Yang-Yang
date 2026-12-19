from uuid import UUID

from sqlalchemy import func, select
from sqlalchemy.orm import Session, aliased

from yangyang.family.models import Family, Membership
from yangyang.identity.models import Account, Person
from yangyang.identity.schema import Model, Profile

from .models import ChildManager, ChildOrigin, JointReviewer, ParentInvitation, ParentLink
from .parents import ParentNotice, Role, valid_manager


class ConfirmedParent(Model):
    nickname: str
    role: Role


class ChildSummary(Model):
    child_ref: UUID
    nickname: str
    parent_nickname: str
    parent_role: Role
    other_parents: list[ConfirmedParent]
    parent_contacts: list[Profile]
    can_invite_elder: bool
    can_invite_parent: bool
    can_invite_joint: bool
    parent_invitations: list[ParentNotice]


def children_for(db: Session, home: Family, me: Profile):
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
            child.nickname,
            Membership.member_ref,
            parent.nickname,
            ParentLink.role,
            primary,
            adult.nickname,
            other.role,
            joint,
            pending,
            JointReviewer,
            viewer.account_id,
            identity.public_id,
            contact.nickname,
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
        .outerjoin(
            JointReviewer,
            (JointReviewer.invitation_id == pending.invitation_id)
            & (JointReviewer.account_id == viewer.account_id),
        )
        .where(ParentLink.family_id == home.family_id, ChildOrigin.created_by == parent.account_id)
        .order_by(ChildOrigin.created_at, child.person_id)
    )
    result = []
    for (
        name,
        ref,
        owner,
        role,
        manager,
        second,
        relation,
        co,
        invite,
        reviewer,
        viewer_id,
        public_id,
        contact_name,
        now,
    ) in db.execute(stmt):
        can_send = (
            not invite
            and valid_manager(manager, now)
            and manager.account_id == viewer_id
            and manager.role == "primary"
        )
        notices = []
        if invite:
            notices.append(
                ParentNotice(
                    invitation_id=invite.invitation_id,
                    kind=invite.kind,
                    direction="sent" if invite.sender_id == viewer_id else "received",
                    expires_at=invite.expires_at,
                    recipient_agreed=invite.recipient_agreed_at is not None,
                    can_review=reviewer is not None and reviewer.reviewed_at is None,
                )
            )
        result.append(
            ChildSummary(
                child_ref=ref,
                nickname=name,
                parent_nickname=owner,
                parent_role=role,
                other_parents=[ConfirmedParent(nickname=second, role=relation)] if relation else [],
                parent_contacts=[Profile(yangyang_id=public_id, nickname=contact_name)]
                if public_id and can_invite_elder and manager and manager.account_id == viewer_id
                else [],
                can_invite_elder=can_invite_elder,
                can_invite_parent=can_send and not relation,
                can_invite_joint=can_send and bool(relation and public_id) and co is None,
                parent_invitations=notices,
            )
        )
    return result
