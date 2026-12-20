import hashlib
import json
from typing import Literal
from uuid import uuid4

from fastapi import APIRouter
from sqlalchemy import cast, select, update
from sqlalchemy.dialects.postgresql import JSONB

from yangyang.care.models import CareGrant
from yangyang.identity.api import DB, Current
from yangyang.identity.models import Account, Person
from yangyang.identity.schema import Model, Problem

from .binding import stop
from .independent import age, guardians, scope
from .joins import now
from .models import ChildManager, ChildOrigin

router = APIRouter(
    prefix="/v1/bindings", responses={n: {"model": Problem} for n in (401, 409, 422)}
)


class PrimaryAction(Model):
    action: Literal["apply", "agree", "deny", "protect", "cancel"]
    ref: str


class PrimaryItem(Model):
    name: str
    state: str
    ref: str
    owner: bool
    vote: bool
    target: str


class PrimaryList(Model):
    items: list[PrimaryItem]


def options(db, actor):
    # 先限定本人代管或被点名的申请，再锁档案重读，避免两个最后答复互相覆盖。
    managed = select(ChildManager.child_id).where(
        ChildManager.account_id == actor,
        ChildManager.role == "primary",
        ChildManager.ends_at.is_(None),
    )
    pending = cast(ChildOrigin.handover, JSONB).contains(
        {"state": "waiting", "required": [str(actor)]}
    )
    query = (
        select(Person, ChildOrigin)
        .join(ChildOrigin, ChildOrigin.child_id == Person.person_id)
        .where(Person.person_id.in_(managed) | pending)
        .order_by(Person.person_id)
        .with_for_update()
        .execution_options(populate_existing=True)
    )
    for p, o in db.execute(query):
        kid = p.person_id
        t = o.handover or {}
        group = guardians(db, kid)
        snapshot = scope(db, kid)
        at = now(db)
        managers = {}
        for m, a in db.execute(
            select(ChildManager, Account)
            .join(Account)
            .where(ChildManager.child_id == kid)
            .order_by(Account.account_id)
            .with_for_update()
        ):
            if a.active and m.starts_at <= at and not m.ends_at and not m.suspended_at:
                managers[str(a.account_id)] = (m, a.public_id)
        source = next((k for k, (m, _) in managers.items() if m.role == "primary"), None)
        if not source:
            continue
        owner = source == str(actor)
        minor = age(db, o) < 18
        snapshot.update(
            group=group if minor else {},
            minor=minor,
            birth=str(o.birth_date),
            child=str(p.account_id),
            source=source,
            active=list(managers),
        )
        waiting = (
            t.get("state") == "waiting"
            and t["snapshot"] == snapshot
            and t["expires"] > now(db).timestamp()
        )
        if waiting:
            vote = str(actor) in t["required"] and str(actor) not in t["votes"]
            if owner or vote:
                yield (
                    PrimaryItem(
                        name=f"{p.nickname} · 档案尾号 {str(kid)[-6:]}",
                        state="waiting",
                        ref=t["ref"],
                        owner=owner,
                        vote=vote,
                        target=managers[t["target"]][1],
                    ),
                    o,
                    t,
                    managers,
                )
            continue
        if not owner:
            continue
        targets = [k for k in managers if k != source and k != str(p.account_id)]
        for target in targets or [None]:
            state = t.get("state", "ready")
            if state == "waiting":
                state = "changed"
            if target and minor and not group:
                state = "blocked"
            required = set(snapshot["group"]) | {source, target}
            if p.account_id:
                required.add(str(p.account_id))
            proposal = {
                "snapshot": snapshot,
                "target": target,
                "required": sorted(required) if target else [],
            }
            key = hashlib.sha256(
                json.dumps([proposal, t.get("ref")], sort_keys=True).encode()
            ).hexdigest()
            yield (
                PrimaryItem(
                    name=f"{p.nickname} · 档案尾号 {str(kid)[-6:]}",
                    state=state,
                    ref=key,
                    owner=True,
                    vote=False,
                    target=managers[target][1] if target else "",
                ),
                o,
                proposal,
                managers,
            )


@router.get("/primary", operation_id="primaryOptions")
def listing(current: Current, db: DB) -> PrimaryList:
    return PrimaryList(items=[row for row, *_ in options(db, current[1].account_id)])


@router.post("/primary", operation_id="primaryDecision")
def decide(body: PrimaryAction, current: Current, db: DB) -> PrimaryItem:
    actor = current[1].account_id
    for row, o, t, managers in options(db, actor):
        if row.ref != body.ref:
            continue
        if row.state != "waiting":
            if body.action == "protect" and not row.target and row.state != "protected":
                t = {"ref": str(uuid4()), "state": "protected"}
            elif body.action == "apply" and row.target and row.state != "blocked":
                t = t | {
                    "ref": str(uuid4()),
                    "state": "waiting",
                    "votes": [str(actor)],
                    "expires": now(db).timestamp() + 604800,
                }
            else:
                stop()
        elif body.action == "cancel" and row.owner:
            t = t | {"state": "cancelled"}
        elif row.vote and body.action in ("agree", "deny"):
            votes = t["votes"] + [str(actor)]
            state = (
                "denied"
                if body.action == "deny"
                else "done"
                if set(votes) == set(t["required"])
                else "waiting"
            )
            t = t | {"state": state, "votes": votes}
        else:
            stop()
        if t["state"] == "done":
            end = now(db)
            managers[t["snapshot"]["source"]][0].ends_at = end
            db.flush()
            successor = managers[t["target"]][0]
            successor.role = "primary"
            successor.authorization_ref = uuid4()
            successor.starts_at = end
            db.execute(
                update(CareGrant)
                .where(
                    CareGrant.child_id == o.child_id,
                    CareGrant.sender_id == managers[t["snapshot"]["source"]][0].account_id,
                    CareGrant.status.in_(["pending", "accepted"]),
                    CareGrant.ends_at > end,
                )
                .values(status="stale")
            )
        o.handover = t
        db.commit()
        return row.model_copy(update={"state": t["state"], "ref": t["ref"]})
    stop()
