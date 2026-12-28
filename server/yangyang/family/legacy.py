"""Owner-only instructions. No delivery, content upload or scheduled execution."""

from typing import Literal
from uuid import UUID

from fastapi import HTTPException, Response
from pydantic import Field
from sqlalchemy import JSON, select
from sqlalchemy.orm import Mapped, mapped_column

from yangyang.children.eligibility import independent_adults
from yangyang.database import Base
from yangyang.identity.api import DB, Current, lock_self
from yangyang.identity.models import Account, Person
from yangyang.identity.schema import Model

from .api import router
from .child_works import check_device
from .gift_api import GiftPermission, inspect_item, locked_roster
from .models import Membership
from .oral_history import require


class LegacyIntent(Base):
    __tablename__ = "legacy_intent"
    owner: Mapped[UUID] = mapped_column(primary_key=True)
    account: Mapped[UUID] = mapped_column(primary_key=True)
    revision: Mapped[int]
    policy: Mapped[str]
    plans: Mapped[dict] = mapped_column(JSON)


class LegacyEntry(Model):
    source: Literal["diary", "gift"]
    digest: str = Field(pattern="^[a-f0-9]{64}$")
    stamp: str = Field(default="", max_length=64)
    condition: Literal["review", "anniversary"]
    health: bool = False
    memoir: bool = False


class LegacyRequest(Model):
    family: UUID
    recipient: UUID
    expected: str
    action: Literal["list", "save", "policy", "withdraw", "overview", "clear"]
    revision: int = 0
    policy: Literal["", "private", "selected", "delete"] = ""
    entries: list[LegacyEntry] = Field(default=[], max_length=40)


class LegacyView(Model):
    revision: int
    policy: str
    entries: list[LegacyEntry]
    paused: bool


@router.post("/legacy", operation_id="legacyIntent")
def legacy(body: LegacyRequest, current: Current, db: DB, response: Response) -> LegacyView:
    check_device(current, response)
    managing = body.action in ("policy", "overview", "clear")
    if managing:
        lock_self(db, current)
        db.refresh(current[0])
        check_device(current, response)
    else:
        scope = locked_roster(db, body.family, current)
    owner = current[2]
    row = db.get(LegacyIntent, (owner.person_id, owner.account_id), with_for_update=True)
    if not row:
        row = LegacyIntent(
            owner=owner.person_id, account=owner.account_id, revision=0, policy="private", plans={}
        )

    if managing:
        if body.action == "overview":
            return LegacyView(revision=row.revision, policy=row.policy, entries=[], paused=False)
        require(row.revision == body.revision)
        plans = dict(row.plans)
        if body.action == "clear":
            plans = {}
        else:
            require(body.policy)
            row.policy = body.policy
            if row.policy != "selected":
                plans = {
                    k: {**v, "entries": [e for e in v["entries"] if e["source"] != "diary"]}
                    for k, v in plans.items()
                }
                plans = {k: v for k, v in plans.items() if v["entries"]}
        row.plans = plans
        row.revision += 1
        db.add(row)
        result = LegacyView(revision=row.revision, policy=row.policy, entries=[], paused=False)
        db.commit()
        return result
    _, members, me = scope
    require(independent_adults(db, owner) and body.recipient in members)
    person = db.get(Person, members[body.recipient].person_id, with_for_update={"read": True})
    require(
        person.account_id
        and person.account_id != owner.account_id
        and independent_adults(db, person)
    )
    target = db.get(Account, person.account_id, populate_existing=True)
    require(
        target.active
        and target.password_hash
        and body.expected == f"{person.nickname} · {target.public_id}"
    )
    key = f"{body.family}:{me.member_ref}:{body.recipient}"

    def check(e):
        if e.source == "diary":
            require(row.policy == "selected" and not e.stamp and not e.health and not e.memoir)
            require(
                not db.scalar(
                    select(GiftPermission.digest)
                    .where(
                        GiftPermission.digest == e.digest,
                        GiftPermission.author.in_(
                            select(Membership.member_ref).filter_by(person_id=owner.person_id)
                        ),
                    )
                    .limit(1)
                )
            )
            return
        grant = db.get(
            GiftPermission,
            (e.digest, body.family, body.recipient, me.member_ref),
            with_for_update=True,
        )
        require(grant)
        item, _ = inspect_item(db, grant, scope)
        require(item.mine and item.ready and item.bound and item.stamp == e.stamp)
        require(item.kind in ("影像", "视频", "语音", "家书", "身高体重变化", "成长里程碑"))
        require(item.kind != "成长里程碑" or e.memoir)
        require(e.health == bool(item.measured) and not (e.health and e.memoir))

    if body.action != "list":
        require(row.revision == body.revision)
        plans = dict(row.plans)
        if body.action == "withdraw":
            require(key in plans)
            del plans[key]
        else:
            require(body.entries and len({e.digest for e in body.entries}) == len(body.entries))
            for entry in body.entries:
                check(entry)
            plans[key] = {
                "account": str(target.account_id),
                "entries": [e.model_dump() for e in body.entries],
            }
        row.plans = plans
        row.revision += 1
        db.add(row)
    entries = []
    paused = False
    if plan := row.plans.get(key):
        try:
            require(plan["account"] == str(target.account_id))
            entries = [LegacyEntry(**e) for e in plan["entries"]]
            for entry in entries:
                check(entry)
        except HTTPException:
            entries = []
            paused = True
    result = LegacyView(entries=entries, revision=row.revision, paused=paused, policy=row.policy)
    db.commit()
    return result
