import secrets
from typing import Literal
from uuid import uuid4

from fastapi import APIRouter, HTTPException, Request
from sqlalchemy import func, select, update

from yangyang.care.models import CareGrant
from yangyang.identity.api import DB, Current, digest
from yangyang.identity.models import Challenge, Person
from yangyang.identity.schema import Model, Problem

from .age_mode import age_mode, completed_years
from .binding import stop
from .joins import now
from .models import ChildManager, ChildOrigin
from .parents import guardian_versions

router = APIRouter(
    prefix="/v1/bindings", responses={n: {"model": Problem} for n in (401, 409, 422)}
)


class TransferAction(Model):
    action: Literal["apply", "agree", "deny", "appeal"]
    ref: str
    receipt: str


class TransferItem(Model):
    name: str
    state: str
    ref: str
    adult: bool
    owner: bool


class Transfers(Model):
    items: list[TransferItem]


def age(db, o):
    return db.scalar(select(completed_years(o.birth_date))) if o.birth_date else -1


def item(p, o, years, owner):
    t = o.transfer or {}
    return TransferItem(
        name=p.nickname,
        state=t.get("state", "ready" if years >= 14 else "young"),
        ref=t.get("ref", ""),
        adult=years >= 18,
        owner=owner,
    )


def scope(db, kid):
    # 与签发照护共用代管行锁，核对期间不能插入新的依赖授权。
    managers = db.scalars(
        select(ChildManager)
        .where(ChildManager.child_id == kid)
        .order_by(ChildManager.account_id)
        .with_for_update()
    ).all()
    grants = db.scalars(
        select(CareGrant)
        .where(CareGrant.child_id == kid, CareGrant.status.in_(["pending", "accepted"]))
        .order_by(CareGrant.grant_id)
        .with_for_update()
    ).all()
    at = now(db)
    return {
        "management": [
            [
                str(m.authorization_ref),
                m.role,
                str(m.starts_at),
                str(m.ends_at),
                str(m.suspended_at),
            ]
            for m in managers
            if not m.ends_at or m.ends_at > at
        ],
        "care": [[str(g.grant_id), g.status] for g in grants if g.ends_at > at],
    }


def guardians(db, kid):
    return {str(k): str(v) for k, v in guardian_versions(db, kid).items()}


@router.get("/independent", operation_id="transfers")
def transfers(current: Current, db: DB) -> Transfers:
    actor = current[1].account_id
    items = []
    for p, o in db.execute(
        select(Person, ChildOrigin)
        .join(ChildOrigin, ChildOrigin.child_id == Person.person_id)
        .where(Person.account_id.is_not(None))
        .order_by(Person.person_id)
    ):
        t = o.transfer or {}
        own = p.account_id == actor
        if not own and (
            t.get("state") != "waiting"
            or str(actor) not in t["guardians"]
            or str(actor) in t["votes"]
        ):
            continue
        years = age(db, o)
        view = item(p, o, years, own)
        if view.state == "waiting" and (
            not 14 <= years < 18
            or guardians(db, p.person_id) != t["guardians"]
            or str(o.birth_date) != t["birth"]
            or t.get("scope") != scope(db, p.person_id)
            or t.get("expires", 0) <= now(db).timestamp()
        ):
            if not own:
                continue
            view.state = "changed"
        items.append(view)
    return Transfers(items=items)


@router.post("/independent", operation_id="transferProfile")
def transfer(body: TransferAction, current: Current, db: DB, request: Request) -> TransferItem:
    actor = current[1].account_id
    own = body.action in ("apply", "appeal")
    query = select(Person).join(ChildOrigin, ChildOrigin.child_id == Person.person_id)
    condition = (
        Person.account_id == actor if own else ChildOrigin.transfer["ref"].as_string() == body.ref
    )
    p = db.scalar(
        query.where(condition).with_for_update().execution_options(populate_existing=True)
    )
    if not p or not p.account_id:
        stop()
    kid = p.person_id
    o = db.get(ChildOrigin, kid, with_for_update=True)
    t = o.transfer or {}
    years = age(db, o)
    if own and body.ref != t.get("ref", ""):
        stop()
    if years < 14 or t.get("state") == "done":
        stop()
    if body.action == "appeal":
        if t.get("state") not in ("waiting", "denied", "blocked") or body.ref != t["ref"]:
            stop()
        t = t | {"state": "appealed"}
    elif years >= 18:
        if not own:
            stop()
        proof = db.get(
            Challenge, digest(request, "review", current[1].public_id), with_for_update=True
        )
        if (
            not proof
            or proof.expires_at <= now(db)
            or not secrets.compare_digest(
                proof.code_key, digest(request, "receipt", "independent:" + body.receipt)
            )
        ):
            stop()
        scope(db, kid)
        db.delete(proof)
        t = {"state": "done", "ref": str(uuid4())}
    else:
        group = guardians(db, kid)
        snapshot = {"guardians": group, "birth": str(o.birth_date), "scope": scope(db, kid)}
        stamp = now(db).timestamp()
        fresh = t.get("expires", 0) > stamp
        if own:
            if (
                fresh
                and t.get("state") == "waiting"
                and all(t[k] == v for k, v in snapshot.items())
            ):
                stop()
            t = snapshot | {
                "state": "waiting" if group else "blocked",
                "ref": str(uuid4()),
                "votes": [],
                "expires": stamp + 7 * 86400,
            }
        else:
            if (
                t.get("state") != "waiting"
                or not fresh
                or t["ref"] != body.ref
                or str(actor) not in group
                or str(actor) in t["votes"]
                or any(t[k] != v for k, v in snapshot.items())
            ):
                stop()
            votes = t["votes"] + [str(actor)]
            state = (
                "denied"
                if body.action == "deny"
                else "done"
                if set(votes) == set(group)
                else "waiting"
            )
            t = t | {"votes": votes, "state": state}
    if t["state"] == "done":
        end = now(db)
        t = t | {"completed": end.isoformat()}
        db.execute(
            update(ChildManager)
            .where(
                ChildManager.child_id == kid,
                (ChildManager.ends_at.is_(None)) | (ChildManager.ends_at > end),
            )
            .values(ends_at=func.greatest(ChildManager.starts_at, end))
        )
        db.execute(
            update(CareGrant)
            .where(
                CareGrant.child_id == kid,
                CareGrant.status.in_(["pending", "accepted"]),
                CareGrant.ends_at > end,
            )
            .values(status="stale")
        )
    o.transfer = t
    result = item(p, o, years, own)
    db.commit()
    return result


class MyAgeMode(Model):
    owner: str
    mode: str
    independent: bool


@router.get("/age-mode", operation_id="myAgeMode")
def my_age_mode(current: Current, db: DB) -> MyAgeMode:
    if not current[0].trusted:
        raise HTTPException(409, "trusted_device_required")
    origin = db.get(ChildOrigin, current[2].person_id)
    return MyAgeMode(
        owner=current[1].public_id,
        mode=age_mode(age(db, origin)) if origin else "",
        independent=bool(origin and (origin.transfer or {}).get("state") == "done"),
    )
