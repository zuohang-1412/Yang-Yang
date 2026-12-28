"""Same-account links carry a selection, never a grant to read the originals."""

import hmac
import os
from typing import Literal
from uuid import UUID

from cryptography.hazmat.primitives.ciphers.aead import AESGCM
from fastapi import HTTPException, Request, Response
from pydantic import Field
from sqlalchemy import select
from sqlalchemy.orm import Mapped, mapped_column

from yangyang.children.independent import my_age_mode
from yangyang.database import Base
from yangyang.identity.api import DB, Current, lock_self
from yangyang.identity.schema import Model

from .api import router
from .child_works import check_device


class StoryLink(Base):
    __tablename__ = "story_links"
    owner: Mapped[UUID] = mapped_column(primary_key=True)
    ref: Mapped[UUID] = mapped_column(primary_key=True)
    sender: Mapped[UUID]
    receiver: Mapped[UUID | None]
    sealed: Mapped[bytes | None]


class StoryLinkRequest(Model):
    action: Literal["create", "list", "withdraw", "claim"]
    ref: str = Field(max_length=36)
    selection: str = Field(default="", max_length=65536)


class StoryLinkRow(Model):
    ref: UUID
    state: str
    sent_here: bool
    received_here: bool


class StoryLinkResult(Model):
    links: list[StoryLinkRow]
    selection: str


def conflict():
    raise HTTPException(409, "link_unavailable")


@router.post("/story-links", operation_id="storyLinks")
def story_links(
    body: StoryLinkRequest, current: Current, db: DB, request: Request, response: Response
) -> StoryLinkResult:
    account, _ = lock_self(db, current)
    session = current[0]
    db.refresh(session)
    check_device(current, response)
    owner, scope = account.account_id, session.scope_id
    if body.action in ("create", "claim"):
        mode = my_age_mode(current, db)
        if mode.mode and not (mode.mode == "ordinary" and mode.independent):
            conflict()
    selection = ""
    if body.action != "list":
        try:
            ref = UUID(body.ref)
        except ValueError:
            conflict()
        link = db.get(StoryLink, (owner, ref), with_for_update=True)
        cipher = AESGCM(hmac.digest(request.app.state.key, b"story-selection-v1", "sha256"))
        aad = owner.bytes + ref.bytes
        if body.action == "create":
            if not body.selection:
                conflict()
            if link:
                if (
                    link.sender != scope
                    or not link.sealed
                    or link.receiver
                    or cipher.decrypt(link.sealed[:12], link.sealed[12:], aad)
                    != body.selection.encode()
                ):
                    conflict()
            else:
                nonce = os.urandom(12)
                db.add(
                    StoryLink(
                        owner=owner,
                        ref=ref,
                        sender=scope,
                        sealed=nonce + cipher.encrypt(nonce, body.selection.encode(), aad),
                    )
                )
        elif not link:
            conflict()
        elif body.action == "withdraw":
            if link.receiver:
                conflict()
            link.sealed = None
        else:
            if not link.sealed or link.sender == scope or link.receiver not in (None, scope):
                conflict()
            link.receiver = scope
            selection = cipher.decrypt(link.sealed[:12], link.sealed[12:], aad).decode()
        db.flush()
    links = [
        StoryLinkRow(
            ref=row.ref,
            state="claimed" if row.receiver else "pending" if row.sealed else "withdrawn",
            sent_here=row.sender == scope,
            received_here=row.receiver == scope,
        )
        for row in db.scalars(
            select(StoryLink).where(StoryLink.owner == owner).order_by(StoryLink.ref)
        )
    ]
    db.commit()
    return StoryLinkResult(links=links, selection=selection)
