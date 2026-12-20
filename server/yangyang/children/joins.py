from datetime import timedelta
from typing import Literal
from uuid import UUID

from fastapi import APIRouter, HTTPException
from pydantic import Field
from sqlalchemy import func, select

from yangyang.family.models import Family, Membership
from yangyang.identity.api import DB, Current
from yangyang.identity.models import Account, Person
from yangyang.identity.schema import Model, Problem

from .api import verified_guardians
from .models import ChildManager, ChildOrigin, GuardianVerification, HomeJoin, JoinVote
from .parents import guardian_versions, valid_manager
from .registration import RosterCheck, latest_version, locked_family

router = APIRouter(
    prefix="/v1/home-joins", responses={n: {"model": Problem} for n in (401, 404, 409, 422)}
)


class JoinInvite(RosterCheck):
    public_id: str = Field(pattern=r"^YY[0-9]{10}$")
    managed: bool


class JoinAction(Model):
    ref: UUID
    action: Literal["accept", "select", "approve", "oppose", "cancel"]
    authorization: str = Field(max_length=36)


class JoinChoice(Model):
    authorization: UUID
    name: str


class JoinItem(Model):
    ref: UUID
    title: str
    role: str
    status: str
    managed: bool
    can_vote: bool
    progress: str


class JoinList(Model):
    choices: list[JoinChoice]
    items: list[JoinItem]


class JoinResult(Model):
    status: str


def unavailable():
    raise HTTPException(409, "join_unavailable")


def now(db):
    return db.scalar(select(func.clock_timestamp()))


def finish(db, j, status):
    j.status = status
    db.commit()
    return JoinResult(status=status)


def existing(db, kid):
    return db.get(ChildOrigin, kid) and db.scalar(
        select(Membership.member_ref).where(Membership.person_id == kid)
    )


@router.get("", operation_id="homeJoins")
def listing(current: Current, db: DB) -> JoinList:
    actor = current[1].account_id
    choices = []
    for m, p, origin in db.execute(
        select(ChildManager, Person, ChildOrigin)
        .join(Person, Person.person_id == ChildManager.child_id)
        .join(ChildOrigin, ChildOrigin.child_id == Person.person_id)
        .where(ChildManager.account_id == actor, Person.account_id.is_(None))
        .order_by(ChildOrigin.created_at)
    ):
        if valid_manager(m, now(db)) and existing(db, p.person_id):
            choices.append(
                JoinChoice(
                    authorization=m.authorization_ref,
                    name=f"{p.nickname} · {origin.created_at:%Y-%m-%d %H:%M:%S} 建档",
                )
            )
    items = []
    verified = {
        r.child_id: r.version
        for r in db.execute(verified_guardians().where(GuardianVerification.account_id == actor))
    }
    for j in db.scalars(
        select(HomeJoin)
        .where(
            (HomeJoin.sender == actor)
            | (HomeJoin.recipient == actor)
            | HomeJoin.ref.in_(select(JoinVote.ref).where(JoinVote.account_id == actor))
        )
        .order_by(HomeJoin.expires.desc())
    ):
        role = (
            "sender" if j.sender == actor else "recipient" if j.recipient == actor else "guardian"
        )
        votes = db.scalars(select(JoinVote).where(JoinVote.ref == j.ref)).all()
        voter = next(
            (v for v in votes if v.account_id == actor and verified.get(j.child_id) == v.version),
            None,
        )
        if role == "guardian" and not voter:
            continue
        home = db.get(Family, j.family_id)
        status = j.status
        if status in ("invited", "review") and (
            j.expires <= now(db) or home.roster_version != j.roster_version
        ):
            status = "stale"
        sender = db.get(Account, j.sender)
        recipient = db.get(Account, j.recipient)
        title = f"{home.name} · 邀请人 {sender.public_id} → {'代管人' if j.managed else '本人'} {recipient.public_id}"
        child = db.get(Person, j.child_id) if j.child_id else None
        if not j.managed and (not child or child.account_id != j.recipient):
            status = "stale"
        if j.status == "review":
            proofs = db.scalars(
                select(GuardianVerification).where(
                    GuardianVerification.child_id == j.child_id,
                    GuardianVerification.state != "revoked",
                )
            ).all()
            valid = {
                r.account_id: r.version
                for r in db.execute(
                    verified_guardians().where(GuardianVerification.child_id == j.child_id)
                )
            }
            manager = db.get(ChildManager, (j.child_id, j.recipient))
            if (
                not child
                or child.account_id
                or not valid_manager(manager, now(db))
                or manager.authorization_ref != j.authorization
                or not valid
                or len(valid) != len(proofs)
                or valid != {v.account_id: v.version for v in votes}
            ):
                status = "stale"
        if child and (
            voter
            or (
                role == "recipient"
                and (
                    (not j.managed and child.account_id == actor)
                    or any(c.authorization == j.authorization for c in choices)
                )
            )
        ):
            title += f" · {child.nickname}"
        items.append(
            JoinItem(
                ref=j.ref,
                title=title,
                role=role,
                status=status,
                managed=j.managed,
                can_vote=bool(voter and voter.agreed is None and status == "review"),
                progress=f"{sum(v.agreed is True for v in votes)}/{len(votes)}"
                if votes and role != "sender"
                else "",
            )
        )
    return JoinList(items=items, choices=choices)


@router.post("", operation_id="inviteHome")
def invite(body: JoinInvite, current: Current, db: DB) -> JoinResult:
    _, account, person = current
    home = locked_family(db, account, person, body.family_id)
    latest_version(home, body)
    target = db.scalar(select(Account).where(Account.public_id == body.public_id, Account.active))
    if not target or target.account_id == account.account_id:
        unavailable()
    for old in db.scalars(
        select(HomeJoin)
        .where(
            HomeJoin.family_id == home.family_id,
            HomeJoin.recipient == target.account_id,
            HomeJoin.managed == body.managed,
            HomeJoin.status.in_(["invited", "review"]),
        )
        .with_for_update()
    ):
        if old.expires > now(db) and old.roster_version == home.roster_version:
            unavailable()
        old.status = "stale"
    db.flush()
    child = None
    if not body.managed:
        child = db.scalar(select(Person.person_id).where(Person.account_id == target.account_id))
        if not child or db.get(Membership, (home.family_id, child)):
            unavailable()
    j = HomeJoin(
        family_id=home.family_id,
        roster_version=home.roster_version,
        sender=account.account_id,
        recipient=target.account_id,
        managed=body.managed,
        child_id=child,
        expires=now(db) + timedelta(days=7),
    )
    db.add(j)
    return finish(db, j, "invited")


@router.post("/decision", operation_id="decideHome")
def decide(body: JoinAction, current: Current, db: DB) -> JoinResult:
    actor = current[1].account_id
    family = db.scalar(select(HomeJoin.family_id).where(HomeJoin.ref == body.ref))
    if body.action != "select" and body.authorization:
        unavailable()
    if not family:
        unavailable()
    # 先锁邀请涉及的账号，再锁家庭，与建档、发送邀请的锁顺序一致。
    parties = db.execute(
        select(HomeJoin.sender, HomeJoin.recipient).where(HomeJoin.ref == body.ref)
    ).one()
    if actor not in parties and not db.get(JoinVote, (body.ref, actor)):
        unavailable()
    db.execute(
        select(Account.account_id)
        .where(Account.account_id.in_(parties))
        .order_by(Account.account_id)
        .with_for_update()
    ).all()
    home = db.get(Family, family, with_for_update=True)
    j = db.get(HomeJoin, body.ref, with_for_update=True)
    if j.status not in ("invited", "review"):
        unavailable()
    if body.action == "cancel" and actor in (j.sender, j.recipient):
        return finish(db, j, "stopped")
    selecting = body.action == "select"
    if j.status == "invited":
        if actor != j.recipient or body.action != ("select" if j.managed else "accept"):
            unavailable()
        if selecting:
            try:
                ref = UUID(body.authorization)
            except ValueError:
                unavailable()
            j.child_id = db.scalar(
                select(ChildManager.child_id).where(
                    ChildManager.account_id == actor, ChildManager.authorization_ref == ref
                )
            )
            if not j.child_id:
                unavailable()
            j.authorization = ref
    else:
        if body.action not in ("approve", "oppose") or not db.get(JoinVote, (j.ref, actor)):
            unavailable()
    kid = db.get(Person, j.child_id, with_for_update=True, populate_existing=True)
    active = set(
        db.scalars(
            select(Account.account_id)
            .where(Account.account_id.in_([actor, j.sender, j.recipient]), Account.active)
            .order_by(Account.account_id)
            .with_for_update()
        )
    )
    admin = db.scalar(
        select(Membership)
        .join(Person)
        .where(
            Person.account_id == j.sender, Membership.family_id == family, Membership.manages_roster
        )
        .with_for_update()
    )
    if (
        not admin
        or active != {actor, j.sender, j.recipient}
        or home.roster_version != j.roster_version
        or not kid
        or (j.managed and not existing(db, j.child_id))
        or db.get(Membership, (family, j.child_id))
        or kid.account_id != (None if j.managed else j.recipient)
    ):
        return finish(db, j, "stale")
    if j.managed:
        manager = db.get(ChildManager, (j.child_id, j.recipient), with_for_update=True)
        versions = guardian_versions(db, j.child_id)
        if (
            not versions
            or not valid_manager(manager, now(db))
            or manager.authorization_ref != j.authorization
            or j.expires <= now(db)
        ):
            return finish(db, j, "stale")
        if selecting:
            for account, version in versions.items():
                db.add(JoinVote(ref=j.ref, account_id=account, version=version))
            return finish(db, j, "review")
        votes = db.scalars(select(JoinVote).where(JoinVote.ref == j.ref).with_for_update()).all()
        if versions != {v.account_id: v.version for v in votes}:
            return finish(db, j, "stale")
        vote = next(v for v in votes if v.account_id == actor)
        if vote.agreed is not None:
            unavailable()
        vote.agreed = body.action == "approve"
        if not vote.agreed:
            return finish(db, j, "stopped")
        if not all(v.agreed for v in votes):
            return finish(db, j, "review")
    if j.expires <= now(db):
        return finish(db, j, "stale")
    db.add(Membership(family_id=family, person_id=j.child_id, manages_roster=False))
    home.roster_version += 1
    return finish(db, j, "joined")
