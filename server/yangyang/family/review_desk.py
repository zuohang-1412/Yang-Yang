"""Local drill desk. No client route and no reusable release authorization."""

import hashlib
import hmac
import json
import os
from datetime import UTC, datetime

from fastapi import HTTPException
from sqlalchemy import select

from .gift_api import GiftPermission, Invitation, inspect_item
from .legacy import LegacyIntent
from .legacy_review import ReviewCase, enabled, expired, participant, serialize
from .models import Family, Membership
from .oral_history import OralHistory, require

FIELDS = ("applicant", "proof", "recipient", "disputeCleared")
ITEM_FIELDS = ("condition", "intent", "permission", "original")


def authorize(secret):
    enabled()
    digest = hashlib.sha256(secret.encode()).hexdigest()
    if len(secret) < 32 or not any(
        hmac.compare_digest(digest, v) for v in os.environ.get("YY_DRILL_DESK_HASH", "").split(",")
    ):
        raise PermissionError
    return digest[:16]


def sources(db, row, digest, stamp):
    invitations = db.scalars(
        select(Invitation)
        .filter_by(family=row.family, author=row.subject, recipient=row.applicant)
        .where(Invitation.state.in_(("pending", "later")))
        .order_by(Invitation.ref)
        .with_for_update()
    )
    return [i for i in invitations if i.event != "未来信" and i.entries.get(digest) == stamp]


def materials(db, row, home, members, person):
    if row.category:
        return [], None
    intent = db.get(LegacyIntent, (person.person_id, row.owner), with_for_update=True)
    key = f"{row.family}:{row.subject}:{row.applicant}"
    plan = intent.plans.get(key, {}) if intent else {}
    items = []
    for e in plan.get("entries", []):
        # Explicit selection permits a missing notice, never substitutes for the original.
        ok = (
            e["source"] == "diary"
            and intent.policy == "selected"
            and plan["account"] == str(row.account)
        )
        if e["source"] == "gift" and plan["account"] == str(row.account):
            grant = db.get(
                GiftPermission,
                (e["digest"], row.family, row.applicant, row.subject),
                with_for_update=True,
            )
            if grant:
                try:
                    item, _ = inspect_item(db, grant, (home, members, members[row.subject]))
                    ok = bool(
                        item.mine
                        and item.ready
                        and item.bound
                        and item.stamp == e["stamp"]
                        and bool(item.measured) == e["health"]
                    )
                except HTTPException:
                    ok = False
        versions = (
            [
                (i.ref, hashlib.sha256(i.payload).hexdigest())
                for i in sources(db, row, e["digest"], e["stamp"])
            ]
            if ok and e["source"] == "gift"
            else []
        )
        items.append((e["digest"], e["condition"], ok, (e["stamp"], versions)))
    clips = db.scalars(
        select(OralHistory)
        .filter_by(
            family=row.family,
            speaker=row.subject,
            owner=row.owner,
            beneficiary=row.applicant,
            state="saved",
        )
        .order_by(OralHistory.ref)
        .with_for_update()
    )
    for clip in clips:
        ok = clip.beneficiary_account == row.account and clip.editor in members
        if ok:
            try:
                ok = participant(db, members[clip.editor])[1].account_id == clip.organizer
            except HTTPException:
                ok = False
        items.append(
            (
                str(clip.ref),
                clip.requirement,
                ok,
                (clip.revision, hashlib.sha256(clip.payload).hexdigest()),
            )
        )
    return items, intent.revision if intent else None


def inspect_case(db, secret, ref):
    authorize(secret)
    return snapshot_for(db, ref, claiming=False)


def snapshot_for(db, ref, *, claiming):
    db.expire_all()
    row = db.get(ReviewCase, ref)
    require(row)
    home = db.get(Family, row.family, with_for_update=True)
    require(home)
    members = {
        m.member_ref: m
        for m in db.scalars(select(Membership).filter_by(family_id=row.family).with_for_update())
    }
    person, b = participant(db, members.get(row.subject))
    _, a = participant(db, members.get(row.applicant))
    require(b.account_id == row.owner and a.account_id == row.account)
    # All families serialize on the same owner before checking related holds.
    serialize(db, row.owner)
    db.refresh(row, with_for_update=True)
    if claiming:
        require(not expired(row) and row.history[-1]["state"] == "reviewed" and not unresolved(row))
    else:
        require(
            (not expired(row) and row.history[-1]["state"] in ("pending", "appealed", "disputed"))
            or unresolved(row)
        )
    items, revision = materials(db, row, home, members, person)
    related = db.scalars(
        select(ReviewCase).filter_by(owner=row.owner, account=row.account, category=row.category)
    )
    others = [r for r in related if r.ref != ref]
    holds = sorted(str(r.ref) for r in others if unresolved(r))
    versions = sorted((str(r.ref), len(r.history)) for r in others)
    facts = [
        str(ref),
        len(row.history) - int(claiming),
        home.roster_version,
        revision,
        items,
        holds,
        versions,
        a.public_id,
        b.public_id,
        expired(row),
    ]
    stamp = hashlib.sha256(json.dumps(facts).encode()).hexdigest()
    return {
        "stamp": stamp,
        "items": items,
        "held": bool(holds),
        "revision": len(row.history),
        "disputed": unresolved(row),
        "expired": expired(row),
        "category": row.category or "legacy",
    }


def unresolved(row):
    for h in reversed(row.history):
        if h["action"] in ("object", "appeal") or (
            h["action"] == "review" and not h["checks"]["disputeCleared"]
        ):
            return True
        if h.get("resolved"):
            return False
    return False


def validate(values, fields):
    require(
        isinstance(values, dict)
        and set(values) == set(fields)
        and all(type(v) is bool for v in values.values())
    )


def decide(db, secret, ref, stamp, checks, findings):
    actor = authorize(secret)
    snapshot = inspect_case(db, secret, ref)
    require(stamp == snapshot["stamp"])
    validate(checks, FIELDS)
    row = db.get(ReviewCase, ref)
    require(isinstance(findings, dict) and set(findings) == {i[0] for i in snapshot["items"]})
    previous = next((h["actor"] for h in reversed(row.history) if h["action"] == "review"), None)
    if unresolved(row) and actor == previous:
        raise PermissionError
    # Neither an objection nor an appeal supplies missing evidence. A request
    # for correction invalidates the preceding packet, even across re-filing.
    packet = next(
        h
        for h in reversed(row.history)
        if h["action"] in ("apply", "correct") or h["state"] == "supplement"
    )
    complete = packet["action"] == "correct" and checks["proof"] and checks["applicant"]
    passed = all(checks.values())
    items = []
    for key, condition, authorized, source in snapshot["items"]:
        detail = findings[key]
        validate(detail, ITEM_FIELDS)
        permitted = (
            complete
            and authorized
            and all(detail[k] for k in ITEM_FIELDS if k != "original")
            and passed
            and not snapshot["held"]
            and not snapshot["expired"]
            and row.history[-1]["state"] in ("pending", "appealed", "disputed")
        )
        items.append(
            {
                "item": key,
                "condition": condition,
                "checks": detail,
                "authorized": authorized,
                "eligible": permitted
                and detail["original"]
                and (len(key) == 36 or bool(source[1])),
                "missing": permitted
                and (not detail["original"] or (len(key) != 36 and not source[1])),
            }
        )
    # Applicant sees only the state of their own paperwork.
    state = "reviewed" if complete else "supplement"
    row.history = [
        *row.history,
        {
            "at": datetime.now(UTC).isoformat(),
            "action": "review",
            "state": state,
            "checks": checks,
            "items": items,
            "stamp": stamp,
            "actor": actor,
            "resolved": complete and passed,
        },
    ]
    db.commit()
