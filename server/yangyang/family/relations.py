import unicodedata
from datetime import date, datetime, timedelta, timezone
from typing import Literal
from uuid import UUID

from fastapi import APIRouter, HTTPException
from pydantic import Field, field_validator
from sqlalchemy import select
from sqlalchemy.orm import Session

from yangyang.children.models import ParentLink
from yangyang.identity.api import DB, Current
from yangyang.identity.models import Account, Person
from yangyang.identity.schema import Model, Problem

from .elder_models import ElderInvitation, ElderLink
from .models import Family, Membership, Partnership, PersonalLabel, WeddingVote

router = APIRouter(prefix="/v1", responses={n: {"model": Problem} for n in (401, 404, 409, 422)})


class HouseholdSelection(Model):
    family_id: UUID


class RelationMember(Model):
    member_ref: UUID
    nickname: str
    personal_label: str
    is_me: bool
    kind: Literal["adult", "child", "elder"]


class ConfirmedLink(Model):
    source: UUID
    target: UUID
    kind: Literal[
        "partner",
        "mother",
        "father",
        "maternal_grandmother",
        "maternal_grandfather",
        "paternal_grandfather",
        "paternal_grandmother",
    ]


class RelationMap(Model):
    family_id: UUID
    name: str
    roster_version: int
    members: list[RelationMember]
    links: list[ConfirmedLink]


class LabelChange(HouseholdSelection):
    member_ref: UUID
    roster_version: int = Field(ge=1)
    label: str = Field(max_length=24)

    @field_validator("label")
    @classmethod
    def clean(cls, value):
        if any(unicodedata.category(c) in ("Cc", "Cs") for c in value):
            raise ValueError("请核对个人备注")
        return value.strip()


class LabelResult(Model):
    label: str


def participant(db: Session, viewer: UUID, home_id: UUID):
    # 完整关系视图仅供建家者。受邀的家长和长辈只读各自确认的关系。
    home = db.scalar(select(Family).where(Family.family_id == home_id).with_for_update(read=True))
    pair = db.scalar(
        select(Partnership)
        .join(
            Person,
            (Partnership.first_id == Person.person_id)
            | (Partnership.second_id == Person.person_id),
        )
        .join(Account, Account.account_id == Person.account_id)
        .where(
            Person.person_id != viewer,
            Account.active,
            Partnership.family_id == home_id,
            (Partnership.first_id == viewer) | (Partnership.second_id == viewer),
        )
        .with_for_update(read=True, of=Partnership)
    )
    if not home or (
        not pair
        and not db.scalar(
            select(Membership.member_ref)
            .where(
                Membership.family_id == home_id,
                Membership.manages_roster,
                ~Membership.family_id.in_(select(Partnership.family_id)),
                Membership.person_id == viewer,
            )
            .with_for_update(read=True, of=Membership)
        )
    ):
        raise HTTPException(404, "family_unavailable")
    return home, pair


@router.post("/family-relations", operation_id="familyRelations")
def family_relations(body: HouseholdSelection, current: Current, db: DB) -> RelationMap:
    viewer = current[2].person_id
    home, pair = participant(db, viewer, body.family_id)
    members = db.execute(
        select(Membership, Person.nickname, PersonalLabel.label)
        .join_from(Membership, Person, Person.person_id == Membership.person_id)
        .outerjoin(Account, Account.account_id == Person.account_id)
        .outerjoin(
            PersonalLabel,
            (PersonalLabel.family_id == Membership.family_id)
            & (PersonalLabel.viewer_id == viewer)
            & (PersonalLabel.target_id == Membership.person_id),
        )
        .where(Membership.family_id == home.family_id, Person.account_id.is_(None) | Account.active)
        .order_by(Membership.joined_at, Membership.member_ref)
    ).all()
    refs = {m.person_id: m.member_ref for m, _, _ in members}
    if viewer not in refs:
        raise HTTPException(404, "family_unavailable")
    group = {viewer: "adult"}
    links = []

    def add(source, target, kind):
        if source in refs and target in refs:
            links.append(ConfirmedLink(source=refs[source], target=refs[target], kind=kind))

    if pair:
        group.update({pair.first_id: "adult", pair.second_id: "adult"})
        if pair.ended_at is None:
            add(pair.first_id, pair.second_id, "partner")
    for edge in db.scalars(
        select(ParentLink)
        .where(ParentLink.family_id == home.family_id)
        .order_by(ParentLink.child_id, ParentLink.parent_id)
    ):
        group[edge.child_id] = "child"
        group[edge.parent_id] = "adult"
        add(edge.child_id, edge.parent_id, edge.role)
    for edge, role in db.execute(
        select(ElderLink, ElderInvitation.role)
        .join(ElderInvitation, ElderInvitation.invitation_id == ElderLink.invitation_id)
        .where(
            ElderLink.family_id == home.family_id,
            ElderInvitation.status == "accepted",
            ElderInvitation.family_id == home.family_id,
            ElderInvitation.child_id == ElderLink.child_id,
        )
        .order_by(ElderLink.child_id, ElderLink.elder_id)
    ):
        group[edge.elder_id] = "elder"
        add(edge.child_id, edge.elder_id, role)
    return RelationMap(
        family_id=home.family_id,
        name=home.name,
        roster_version=home.roster_version,
        members=[
            RelationMember(
                member_ref=m.member_ref,
                nickname=name,
                personal_label=label or "",
                is_me=m.person_id == viewer,
                kind=group[m.person_id],
            )
            for m, name, label in members
            if m.person_id in group
        ],
        links=links,
    )


@router.post("/member-labels", operation_id="setMemberLabel")
def set_label(body: LabelChange, current: Current, db: DB) -> LabelResult:
    viewer = current[2].person_id
    home, _ = participant(db, viewer, body.family_id)
    if home.roster_version != body.roster_version:
        raise HTTPException(409, "roster_changed")
    target = db.scalar(
        select(Membership)
        .join(Person, Person.person_id == Membership.person_id)
        .outerjoin(Account, Account.account_id == Person.account_id)
        .where(
            Person.account_id.is_(None) | Account.active,
            Membership.family_id == home.family_id,
            Membership.member_ref == body.member_ref,
            Membership.person_id != viewer,
        )
        .with_for_update(of=Membership)
    )
    if not target:
        raise HTTPException(404, "member_unavailable")
    previous = db.get(PersonalLabel, (home.family_id, viewer, target.person_id))
    if previous:
        if body.label:
            previous.label = body.label
        else:
            db.delete(previous)
    elif body.label:
        db.add(
            PersonalLabel(
                family_id=home.family_id,
                viewer_id=viewer,
                target_id=target.person_id,
                label=body.label,
            )
        )
    db.commit()
    return LabelResult(label=body.label)


class WeddingConfirmation(HouseholdSelection):
    relation: UUID
    revision: int = Field(ge=0)
    day: str = Field(pattern=r"^[0-9]{4}-[0-9]{2}-[0-9]{2}$")

    @field_validator("day")
    @classmethod
    def calendar_day(cls, value):
        # 日期按设备所在地填写。服务端排除所有时区都还未到的日期。
        latest = datetime.now(timezone(timedelta(hours=14))).date()
        if date.fromisoformat(value) > latest:
            raise ValueError("请核对领证日期")
        return value


class WeddingState(HouseholdSelection):
    relation: UUID
    revision: int
    my_day: str
    status: Literal["empty", "waiting", "requested", "conflict", "confirmed"]
    partner_id: str
    partner_ref: UUID
    roster_version: int
    label: str


def wedding_state(body: HouseholdSelection, viewer: UUID, db: Session):
    # 与解除关系采用相同锁序。另一方提交不会使本人的版本失效。
    if isinstance(body, WeddingConfirmation):
        db.get(Family, body.family_id, with_for_update=True)
    home, pair = participant(db, viewer, body.family_id)
    if not pair or pair.ended_at:
        raise HTTPException(404, "partnership_unavailable")
    other = pair.second_id if viewer == pair.first_id else pair.first_id
    partner = db.get(Membership, (home.family_id, other))
    if not partner or not db.get(Membership, (home.family_id, viewer)):
        raise HTTPException(404, "partnership_unavailable")
    relation = pair.invitation_id
    mine = db.get(WeddingVote, (relation, viewer))
    peer = db.get(WeddingVote, (relation, other))
    revision = mine.revision if mine else 0
    if isinstance(body, WeddingConfirmation):
        if body.relation != relation:
            raise HTTPException(409, "partnership_changed")
        if not mine or mine.day != body.day:
            if revision != body.revision or (mine and peer and mine.day == peer.day):
                raise HTTPException(409, "wedding_changed")
            if not mine:
                mine = WeddingVote(relation=relation, voter=viewer)
                db.add(mine)
            mine.day = body.day
            mine.revision = revision + 1
    label = db.get(PersonalLabel, (home.family_id, viewer, other))
    status = "requested" if peer else "empty"
    if mine:
        status = "waiting"
        if peer:
            status = "confirmed" if mine.day == peer.day else "conflict"
    result = WeddingState(
        family_id=home.family_id,
        relation=relation,
        revision=mine.revision if mine else 0,
        my_day=mine.day if mine else "",
        status=status,
        partner_id=db.get(Account, db.get(Person, other).account_id).public_id,
        partner_ref=partner.member_ref,
        roster_version=home.roster_version,
        label=label.label if label else "",
    )
    db.commit()
    return result


@router.post("/wedding", operation_id="readWedding")
def read_wedding(body: HouseholdSelection, current: Current, db: DB) -> WeddingState:
    return wedding_state(body, current[2].person_id, db)


@router.post("/wedding/confirm", operation_id="confirmWedding")
def confirm_wedding(body: WeddingConfirmation, current: Current, db: DB) -> WeddingState:
    return wedding_state(body, current[2].person_id, db)
