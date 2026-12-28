"""One explicitly requested household. Never return the other rosters or device lists."""

import hmac

from cryptography.hazmat.primitives.ciphers.aead import AESGCM
from fastapi import APIRouter, HTTPException, Request, Response
from sqlalchemy import select

from yangyang.identity.api import DB, Current
from yangyang.identity.schema import Model, Problem

from .child_works import check_device
from .expenses import Expense, ExpenseUse
from .gift_api import Invitation, checked_entries, locked_roster, pages_for
from .models import Partnership, PhotoGrant
from .photos import PhotoInfo, PhotoScope, check, info, readable

router = APIRouter(responses={n: {"model": Problem} for n in (401, 403, 409, 422)})


class HomeLetter(Model):
    author: str = ""
    text: str


class HomeView(PhotoScope):
    owner: str
    profile_number: str
    letters: list[HomeLetter]
    photos: list[PhotoInfo]
    expenses: list[ExpenseUse]


@router.post("/v1/home-view", operation_id="homeView")
def home_view(
    body: PhotoScope, current: Current, db: DB, request: Request, response: Response
) -> HomeView:
    check_device(current, response)
    scope = locked_roster(db, body.family, current)
    if scope[2].member_ref != body.member:
        raise HTTPException(409, "roster_changed")
    me = current[2].person_id
    result = HomeView(
        **body.model_dump(),
        owner=current[1].public_id,
        profile_number="P"
        + hmac.digest(request.app.state.key, b"self-profile-v1:" + me.bytes, "sha256")[:12]
        .hex()
        .upper(),
        letters=[],
        photos=[],
        expenses=[],
    )
    cipher = AESGCM(hmac.digest(request.app.state.key, b"gift-preview-v1", "sha256"))
    for invite in db.scalars(
        select(Invitation)
        .where(
            Invitation.family == body.family,
            Invitation.recipient == body.member,
            Invitation.state == "pending",
            Invitation.event != "未来信",
        )
        .order_by(Invitation.ref)
        .with_for_update()
    ):
        try:
            items = checked_entries(db, scope, invite)
        except HTTPException as exc:
            if exc.status_code != 409:
                raise
            continue
        if any(i.kind == "家书" for i in items.values()):
            result.letters.extend(
                HomeLetter(text=p.value, author=p.author)
                for p in pages_for(db, scope, invite, items, cipher)
                if p.kind == "家书"
            )
    for pair in db.scalars(
        select(Partnership)
        .where(
            Partnership.family_id == body.family,
            Partnership.ended_at.is_(None),
            Partnership.first_stopped.is_(None),
            Partnership.second_stopped.is_(None),
            (Partnership.first_id == me) | (Partnership.second_id == me),
        )
        .with_for_update()
    ):
        ids = {pair.first_id, pair.second_id}
        if not ids <= {m.person_id for m in scope[1].values()}:
            continue
        for entry in db.scalars(
            select(Expense)
            .where(Expense.relation == pair.invitation_id)
            .order_by(Expense.operation)
        ):
            if {entry.author, entry.peer} == ids:
                result.expenses.append(
                    ExpenseUse(label=entry.payload["label"], cents=entry.payload["cents"])
                )
    try:
        people = check(body, current, db, photo=True)
    except HTTPException as exc:
        if exc.detail != "membership_required":
            raise
        return result
    for row in db.scalars(
        select(PhotoGrant)
        .where(
            PhotoGrant.family == body.family,
            PhotoGrant.recipient == body.member,
            PhotoGrant.target == current[0].scope_id,
            PhotoGrant.access != "revoked",
        )
        .order_by(PhotoGrant.asset)
        .with_for_update()
    ):
        if row.sender in people and readable(db, row, people):
            result.photos.append(info(row))
    return result
