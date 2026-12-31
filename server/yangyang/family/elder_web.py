"""A locator alone grants nothing. Revalidate the selected preview on every access."""

from base64 import b64encode
from datetime import UTC, datetime, timedelta
from pathlib import Path
from secrets import compare_digest, token_urlsafe
from uuid import UUID, uuid4

from fastapi import APIRouter, HTTPException, Request, Response
from fastapi.responses import HTMLResponse
from pydantic import Field, StrictBool
from sqlalchemy import JSON, DateTime, select
from sqlalchemy.orm import Mapped, mapped_column

from yangyang.access import stage
from yangyang.database import Base
from yangyang.identity.api import DB, Current, digest
from yangyang.identity.models import Account
from yangyang.identity.passwords import verify_password
from yangyang.identity.schema import Model, Problem

from .family_groups import FamilyGroup, adult_roster, catalog, scope, valid
from .models import Family
from .photos import preview

router = APIRouter()


class Grant(Base):
    __tablename__ = "elder_web"
    link: Mapped[UUID] = mapped_column(primary_key=True)
    family: Mapped[UUID]
    owner: Mapped[UUID]
    reader: Mapped[UUID]
    tickets: Mapped[list] = mapped_column(JSON)
    expires: Mapped[datetime] = mapped_column(DateTime(timezone=True))
    revoked: Mapped[bool]
    rights: Mapped[dict] = mapped_column(JSON)
    events: Mapped[list] = mapped_column(JSON)
    session: Mapped[str]


class WebEntry(Model):
    text: str


class WebRequest(Model):
    family: UUID
    reader: str
    tickets: list[WebEntry]
    action: str = ""
    link: str = ""
    minutes: int = 0
    comment: bool = False
    download: bool = False
    forward: bool = False


class WebStatus(Model):
    link: str
    expires: str
    events: list[WebEntry]
    rights: list[WebEntry]


def require(ok):
    if not ok:
        raise HTTPException(403, "web_denied")


def available_items(db, family, owner, reader, tickets, roster):
    """Keep the original slot numbers even when an earlier item is removed."""
    require(owner in roster and reader in roster)
    selected = {
        t["ticket"]: t
        for group in db.scalars(select(FamilyGroup).filter_by(family=family, owner=owner))
        for t in group.tickets
        if t["ticket"] in tickets and t["reader"] == str(roster[reader])
    }
    require(selected)
    _, sources = catalog(db, family, owner, roster, {t["source"] for t in selected.values()})
    return {
        i: sources[selected[key]["source"]][1]
        for i, key in enumerate(tickets)
        if key in selected and valid(selected[key], sources)
    }


@router.post(
    "/v1/elder-web",
    operation_id="elderWeb",
    responses={403: {"model": Problem}, 422: {"model": Problem}},
)
def manage(body: WebRequest, current: Current, db: DB, response: Response) -> WebStatus:
    owner, roster = scope(body, current, db, response)
    closed = not stage()
    require(not closed or body.action == "revoke")
    reader = next((a for a, r in roster.items() if str(r) == body.reader), None)
    require(reader)
    rows = list(
        db.scalars(
            select(Grant)
            .filter_by(family=body.family, owner=owner, reader=reader)
            .order_by(Grant.expires)
            .with_for_update()
        )
    )
    now = datetime.now(UTC)
    active = next((r for r in rows if not r.revoked and r.expires > now), None)
    if body.action == "create":
        require(not active and 1 <= body.minutes <= 43200)
        tickets = [item.text for item in body.tickets]
        require(0 < len(tickets) <= 20 and len(set(tickets)) == len(tickets))
        require(
            len(available_items(db, body.family, owner, reader, tickets, roster)) == len(tickets)
        )
        active = Grant(
            link=uuid4(),
            family=body.family,
            owner=owner,
            reader=reader,
            tickets=tickets,
            expires=now + timedelta(minutes=body.minutes),
            revoked=False,
            rights={k: getattr(body, k) for k in ("comment", "download", "forward")},
            events=[],
            session="",
        )
        db.add(active)
        rows.append(active)
    elif body.action == "revoke":
        require(active and str(active.link) == body.link)
        active.revoked = True
        active.session = ""
        active = None
    else:
        require(not body.action)
    result = WebStatus(
        link=str(active.link) if active else "",
        expires=active.expires.isoformat() if active else "",
        events=[] if closed else [WebEntry(text=e) for row in rows for e in row.events],
        rights=[WebEntry(text=k) for k, v in active.rights.items() if v] if active else [],
    )
    db.commit()
    return result


class Visit(Model):
    link: UUID
    index: int = 0
    action: str
    phone: str = Field(default="", max_length=11)
    password: str = Field(default="", max_length=128, repr=False)
    confirmed: StrictBool = False
    token: str = Field(default="", max_length=100, repr=False)
    message: str = Field(default="", max_length=200)


@router.post("/elder/access", include_in_schema=False)
def access(body: Visit, request: Request, db: DB):
    require(stage())
    family = db.scalar(select(Grant.family).filter_by(link=body.link))
    require(family)
    db.get(Family, family, with_for_update=True)
    g = db.get(Grant, body.link, with_for_update=True)
    require(g and not g.revoked and g.expires > datetime.now(UTC))
    account = db.get(Account, g.reader, with_for_update=True)
    require(stage())
    require(account and account.active and account.phone_key and account.password_hash)

    def fingerprint(token):
        return digest(
            request, "elder-web", token + account.phone_key.hex() + account.password_hash.hex()
        ).hex()

    a = body.action
    if a == "login":
        require(
            body.confirmed
            and body.password
            and digest(request, "phone", body.phone) == account.phone_key
        )
        verify_password(db, account, body.password)
    else:
        expiration, _, stored = g.session.partition("/")
        require(body.token and stored and compare_digest(stored, fingerprint(body.token)))
        require(int(expiration) > datetime.now(UTC).timestamp())
    available = available_items(db, family, g.owner, g.reader, g.tickets, adult_roster(db, family))
    require(available)
    result = {"items": list(available)}
    if a == "login":
        result["token"] = token_urlsafe(32)
        g.session = (
            str(int(datetime.now(UTC).timestamp()) + 900) + "/" + fingerprint(result["token"])
        )
        result["rights"] = [k for k, v in g.rights.items() if v]
    elif a == "logout":
        g.session = ""
    elif a == "check":
        pass
    else:
        require(a == "view" or g.rights.get(a))
        if a in ("view", "download"):
            require(body.index in available)
            result["image"] = b64encode(preview(available[body.index])).decode()
        if a == "comment":
            require(body.message.strip())
    now = datetime.now(UTC)
    require(now < g.expires)
    result["remaining"] = int((g.expires - now).total_seconds())
    if a != "check":
        label = {
            "login": "本人确认",
            "view": "查看",
            "download": "下载预览",
            "forward": "复制链接",
            "comment": "评论",
            "logout": "退出",
        }[a]
        g.events = [
            *g.events,
            now.isoformat(timespec="seconds")
            + " "
            + label
            + (" · " + body.message.strip() if a == "comment" else ""),
        ]
    db.commit()
    return result


@router.get("/elder", include_in_schema=False)
def page():
    return HTMLResponse(
        Path(__file__).with_name("elder.html").read_text(),
        headers={
            "Referrer-Policy": "no-referrer",
            "Content-Security-Policy": "default-src 'none'; img-src data:; connect-src 'self'; script-src 'unsafe-inline'; style-src 'unsafe-inline'; frame-ancestors 'none'; form-action 'none'",
        },
    )
