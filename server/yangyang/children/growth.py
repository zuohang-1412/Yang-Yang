import hmac
import re
from datetime import UTC, date, datetime
from decimal import Decimal
from typing import Literal
from uuid import UUID, uuid5
from zoneinfo import ZoneInfo

from fastapi import APIRouter, HTTPException, Request
from sqlalchemy import func, select
from sqlalchemy.dialects.postgresql import insert
from sqlalchemy.orm import aliased

from yangyang.family.models import Family, Membership
from yangyang.identity.api import DB, Current
from yangyang.identity.models import Account, Person
from yangyang.identity.schema import Model, Problem

from .models import ChildManager, ClinicChange, GrowthEntry, GrowthShare, ToothChange
from .parents import valid_manager

router = APIRouter(prefix="/v1", responses={422: {"model": Problem}, 409: {"model": Problem}})
Activity = Literal["walk", "read", "height", "weight", "vaccine"]
HEALTH = {"measurement", "height", "weight", "vaccine"}


class GrowthTarget(Model):
    family: str
    viewer: str
    ticket: str
    active: bool


class GrowthDecision(Model):
    ticket: str
    action: Literal["share", "stop"]


class GrowthRecord(Model):
    fact: str
    activity: Literal["walk", "read", "height", "weight", "vaccine", "measurement", "milestone"]
    created_at: str
    targets: list[GrowthTarget]
    incoming: bool
    recorder: str = ""


class Tooth(Model):
    position: str
    day: str


class ToothEvent(Tooth):
    current_position: str
    event: str
    recorder: str


class GrowthCard(Model):
    tooth_history: list[ToothEvent] = []  # noqa: RUF012 - Pydantic 为每张卡复制默认列表
    reading_target: str = ""
    teeth: list[Tooth]
    tooth_revision: int
    clinic_day: str = ""
    clinic_revision: int = 0
    home: str
    family: str
    child: str
    viewers: str
    shared: bool
    ticket: str
    entries: list[GrowthRecord]


class GrowthList(Model):
    items: list[GrowthCard]


class GrowthInput(Model):
    amount: int = 0
    vaccine: int = 0
    ticket: str
    activity: Activity


class GrowthResult(Model):
    saved: bool


def scopes(db, actor, key, *, with_names=False):
    adult = aliased(Membership)
    who = aliased(Person)
    rows = db.execute(
        select(Membership, Family, Person.nickname, adult.member_ref)
        .select_from(Membership)
        .join(Family, Family.family_id == Membership.family_id)
        .join(Person, Person.person_id == Membership.person_id)
        .join(adult, adult.family_id == Family.family_id)
        .join(who, who.person_id == adult.person_id)
        .join(ChildManager, ChildManager.child_id == Membership.person_id)
        .where(who.account_id == actor, ChildManager.account_id == actor)
        .order_by(Membership.person_id, Membership.family_id)
        .with_for_update(read=True, of=[Membership, adult, Family])
    )
    for member, home, name, viewer in rows:
        kid = member.person_id
        managers = db.scalars(
            select(ChildManager)
            .where(ChildManager.child_id == kid)
            .order_by(ChildManager.account_id)
            .with_for_update(read=True)
        ).all()
        now = db.scalar(select(func.clock_timestamp()))
        active = [m for m in managers if valid_manager(m, now)]
        if not any(m.account_id == actor for m in active):
            continue
        # 任一代管人交接都会改变同一孩子在各家的凭据。
        snapshot = [
            (m.account_id, m.authorization_ref, m.role, m.starts_at, m.ends_at) for m in active
        ]
        viewers = db.execute(
            select(Person.nickname, Membership.member_ref, Person.account_id)
            .select_from(Membership)
            .join(Person, Person.person_id == Membership.person_id)
            .join(Account, Account.account_id == Person.account_id)
            .where(
                Membership.family_id == home.family_id,
                Account.active,
                Person.account_id.in_([m.account_id for m in active]),
            )
            .order_by(Membership.member_ref)
        ).all()
        audience = "、".join(
            "我" if uid == actor else f"{nick}（{str(ref)[-6:]}）" for nick, ref, uid in viewers
        )
        data = (
            "growth-v1",
            actor,
            viewer,
            member.member_ref,
            home.roster_version,
            kid,
            snapshot,
            audience,
        )
        ticket = hmac.digest(key, repr(data).encode(), "sha256").hex()
        row = member, home, name, ticket, audience
        if with_names:
            yield *row, {uid: "我" if uid == actor else nick for nick, _, uid in viewers}
        else:
            yield row


def destinations(db, entry, key):
    # 仅原作者所在的有效代管范围，目标家必须有独立获权的代管人。
    if entry.activity not in HEALTH:
        return
    source = next(
        (row for row in scopes(db, entry.author, key) if row[0].member_ref == entry.member_ref),
        None,
    )
    if source is None:
        return
    child = source[0].person_id
    for manager in db.scalars(
        select(ChildManager)
        .join(Account, Account.account_id == ChildManager.account_id)
        .where(
            ChildManager.child_id == child, Account.active, ChildManager.account_id != entry.author
        )
    ):
        for member, home, _, stamp, _ in scopes(db, manager.account_id, key):
            if member.person_id != child or member.member_ref == entry.member_ref:
                continue
            family = f"{home.name} · {str(member.member_ref)[-6:]}"
            viewer, ref = db.execute(
                select(Person.nickname, Membership.member_ref)
                .join(Membership, Membership.person_id == Person.person_id)
                .where(
                    Person.account_id == manager.account_id, Membership.family_id == home.family_id
                )
            ).one()
            viewer = f"{viewer}（{str(ref)[-6:]}）"
            snapshot = (
                source[3],
                stamp,
                entry.entry_id,
                entry.fact,
                entry.created_at,
                family,
                viewer,
            )
            audience = hmac.digest(key, repr(snapshot).encode(), "sha256").hex()
            share = db.get(GrowthShare, (manager.account_id, entry.entry_id, member.member_ref))
            active = bool(share and share.active and share.audience == audience)
            generation = share.generation if share else 0
            token = hmac.digest(key, f"{audience}:{generation}:{active}".encode(), "sha256").hex()
            yield (
                member.member_ref,
                manager.account_id,
                audience,
                GrowthTarget(
                    family=family, viewer=viewer, ticket=f"{entry.entry_id}.{token}", active=active
                ),
            )


def timeline_recorder(key, member, author, names):
    if names and author in names:
        return names[author]
    # 限于同一档案的署名，避免暴露原记录人的账号。
    alias = hmac.digest(key, f"health:{member.member_ref}:{author}".encode(), "sha256")
    return "记录人 " + alias.hex()[:10]


def history(db, member, actor, key, names=None, *, timeline=False):
    incoming = select(GrowthShare.entry_id).where(
        GrowthShare.reader == actor, GrowthShare.target == member.member_ref, GrowthShare.active
    )
    entries = db.scalars(
        select(GrowthEntry)
        .where((GrowthEntry.member_ref == member.member_ref) | GrowthEntry.entry_id.in_(incoming))
        .order_by(GrowthEntry.created_at.desc(), GrowthEntry.entry_id)
    )
    for entry in entries:
        external = entry.member_ref != member.member_ref
        targets = []
        if external:
            if not any(
                target == member.member_ref and reader == actor and option.active
                for target, reader, _, option in destinations(db, entry, key)
            ):
                continue
        elif entry.author == actor:
            targets = [option for _, _, _, option in destinations(db, entry, key)]
        recorder = ""
        if not external:
            if timeline:
                recorder = timeline_recorder(key, member, entry.author, names)
            elif names and entry.activity in ("measurement", "read"):
                recorder = names.get(entry.author, "")
        yield GrowthRecord(
            # 旧客户端只凭 cm 匹配身高，不能让它将头围或观察里的数字画成身高。
            activity="milestone"
            if entry.activity == "measurement" and "|" in entry.fact
            else entry.activity,
            fact=measurement_label(entry.fact) if entry.activity == "measurement" else entry.fact,
            created_at=entry.created_at.isoformat(),
            targets=targets,
            incoming=external,
            recorder=recorder,
        )


@router.post("/growth/share", operation_id="shareGrowth")
def decide(body: GrowthDecision, request: Request, current: Current, db: DB) -> GrowthResult:
    actor = current[1].account_id
    key = request.app.state.key
    try:
        entry_id = UUID(body.ticket.partition(".")[0])
    except ValueError:
        raise HTTPException(409, "growth_unavailable") from None
    for entry in db.scalars(
        select(GrowthEntry)
        .where(
            GrowthEntry.entry_id == entry_id,
            GrowthEntry.author == actor,
            GrowthEntry.activity.in_(HEALTH),
        )
        .order_by(GrowthEntry.entry_id)
        .with_for_update()
    ):
        for target, reader, audience, option in destinations(db, entry, key):
            share = db.get(GrowthShare, (reader, entry.entry_id, target))
            desired = body.action == "share"
            if (
                share
                and share.audience == audience
                and share.active == desired
                and share.last_ticket == body.ticket
            ):
                return GrowthResult(saved=True)
            if option.ticket != body.ticket or option.active == desired:
                continue
            db.merge(
                GrowthShare(
                    entry_id=entry.entry_id,
                    target=target,
                    reader=reader,
                    audience=audience,
                    generation=share.generation + 1 if share else 1,
                    active=desired,
                    last_ticket=body.ticket,
                )
            )
            db.commit()
            return GrowthResult(saved=True)
    raise HTTPException(409, "growth_unavailable")


@router.get("/growth", operation_id="myGrowth")
def growth(request: Request, current: Current, db: DB) -> GrowthList:
    items = []
    for member, home, name, ticket, audience, names in scopes(
        db, current[1].account_id, request.app.state.key, with_names=True
    ):
        count = db.scalar(
            select(func.count())
            .select_from(Membership)
            .where(Membership.person_id == member.person_id)
        )
        latest = latest_clinic(db, member.member_ref)
        chart, revision, paths = tooth_chart(db, member.member_ref)
        manager = db.get(ChildManager, (member.person_id, current[1].account_id))
        items.append(
            GrowthCard(
                reading_target=f"{home.family_id}/{member.member_ref}/{manager.authorization_ref}",
                teeth=[Tooth(position=p, day=row.day.isoformat()) for p, row in chart.items()],
                tooth_history=[
                    ToothEvent(
                        current_position=p,
                        position=row.position,
                        day=row.day.isoformat(),
                        event=row.event,
                        recorder=timeline_recorder(
                            request.app.state.key, member, row.author, names
                        ),
                    )
                    for p, rows in paths.items()
                    for row in rows
                ],
                tooth_revision=revision,
                clinic_day=latest.day.isoformat() if latest and latest.day else "",
                clinic_revision=latest.revision if latest else 0,
                home=str(home.family_id),
                family=f"{home.name} · {str(member.member_ref)[-6:]}",
                child=name,
                viewers=audience,
                shared=count > 1,
                ticket=ticket,
                entries=list(
                    history(db, member, current[1].account_id, request.app.state.key, names)
                ),
            )
        )
    return GrowthList(items=items)


@router.post("/growth", operation_id="addGrowth")
def add_growth(body: GrowthInput, request: Request, current: Current, db: DB) -> GrowthResult:
    actor = current[1].account_id
    for member, _, _, ticket, _ in scopes(db, actor, request.app.state.key):
        if hmac.compare_digest(body.ticket.encode(), ticket.encode()):
            n = body.amount
            if body.activity != "vaccine" and body.vaccine:
                raise HTTPException(422, "invalid_measurement")
            match body.activity:
                case "height" if 0 < n <= 3000:
                    fact = f"身高 {n / 10:g} cm"
                case "weight" if 0 < n <= 5000:
                    fact = f"体重 {n / 10:g} kg"
                case "vaccine" if 1 <= n <= 9 and body.vaccine in (1, 2):
                    fact = f"疫苗 {'AB'[body.vaccine - 1]} 第 {n} 剂"
                    if prior_vaccinations(db, member, actor, request.app.state.key, fact):
                        raise HTTPException(409, "growth_unavailable")
                case "walk" | "read" if n == 0:
                    fact = ""
                case _:
                    raise HTTPException(422, "invalid_measurement")
            db.add(
                GrowthEntry(
                    member_ref=member.member_ref, author=actor, activity=body.activity, fact=fact
                )
            )
            db.commit()
            return GrowthResult(saved=True)
    raise HTTPException(409, "growth_unavailable")


class MeasurementInput(Model):
    request_id: str
    ticket: str
    measured: str
    cm: str
    kg: str
    head_cm: str = ""
    observation: str = ""
    confirmed: bool


def reading(raw, unit, limit, places):
    if not raw:
        return "未记录"
    if (
        not re.fullmatch(rf"(?:0|[1-9][0-9]{{0,2}})(?:\.[0-9]{{1,{places}}})?", raw)
        or not 0 < Decimal(raw) <= limit
    ):
        raise HTTPException(422, "invalid_measurement")
    return f"{raw} {unit}"


def measurement_label(fact):
    if "|" not in fact:
        return fact
    measured, cm, kg, head, note = fact.split("|", 4)
    label = (
        f"{measured} · 手录 · 身高 {reading(cm, 'cm', 300, 1)}"
        f" · 体重 {reading(kg, 'kg', 500, 3)} · 头围 {reading(head, 'cm', 100, 1)}"
    )
    return f"{label} · 发育观察 {note}" if note else label


@router.post("/growth/measurements", operation_id="measureGrowth")
def measure(body: MeasurementInput, request: Request, current: Current, db: DB) -> GrowthResult:
    actor = current[1].account_id
    try:
        operation = UUID(body.request_id)
        when = datetime.fromisoformat(body.measured)
    except ValueError:
        raise HTTPException(422, "invalid_measurement") from None
    if (
        not body.confirmed
        or not (body.cm or body.kg or body.head_cm or body.observation)
        or len(body.observation) > 20
        or not body.observation.isprintable()
        or body.observation.strip() != body.observation
        or when.tzinfo is None
        or when.isoformat(timespec="minutes") != body.measured
        or when.year < 1900
        or when > datetime.now(UTC)
    ):
        raise HTTPException(422, "invalid_measurement")
    height = reading(body.cm, "cm", 300, 1)
    weight = reading(body.kg, "kg", 500, 3)
    fact = f"{body.measured} · 手录 · 身高 {height} · 体重 {weight}"
    if body.head_cm or body.observation:
        reading(body.head_cm, "cm", 100, 1)
        # 22 + 5 + 7 + 5 + 20 + 4 = 63，保留旧请求重放时的原始格式。
        fact = f"{body.measured}|{body.cm}|{body.kg}|{body.head_cm}|{body.observation}"
    for member, _, _, ticket, _ in scopes(db, actor, request.app.state.key):
        if not hmac.compare_digest(ticket.encode(), body.ticket.encode()):
            continue
        key = uuid5(actor, f"measurement:{operation}")
        values = {
            "entry_id": key,
            "author": actor,
            "member_ref": member.member_ref,
            "activity": "measurement",
            "fact": fact,
        }
        db.execute(
            insert(GrowthEntry).values(**values).on_conflict_do_nothing(index_elements=["entry_id"])
        )
        row = db.get(GrowthEntry, key)
        if any(getattr(row, k) != v for k, v in values.items()):
            raise HTTPException(409, "growth_unavailable")
        db.commit()
        return GrowthResult(saved=True)
    raise HTTPException(409, "growth_unavailable")


class VaccinationInput(Model):
    ticket: str
    request_id: str
    project: str
    dose: int
    given: str
    clinic: str


class VaccinationResult(Model):
    previous: str


def vaccine_key(value):
    return "".join(value.split()).casefold()


def prior_vaccinations(db, member, actor, key, label):
    # 同一本家孩子串行登记，跨家仅核对当前有效的逐项分享，避免以重复响应探测私有记录。
    db.execute(select(func.pg_advisory_xact_lock(member.member_ref.int >> 65)))
    return [
        r.fact
        for r in history(db, member, actor, key)
        if r.activity == "vaccine" and vaccine_key(r.fact.split(" · ")[0]) == vaccine_key(label)
    ]


@router.post("/growth/vaccinations", operation_id="recordVaccination")
def vaccinate(
    body: VaccinationInput, request: Request, current: Current, db: DB
) -> VaccinationResult:
    actor = current[1].account_id
    key = request.app.state.key
    try:
        operation = UUID(body.request_id)
        given = date.fromisoformat(body.given)
    except ValueError:
        raise HTTPException(422, "invalid_vaccination") from None
    project, clinic = body.project.strip(), body.clinic.strip()
    label = f"{project} 第 {body.dose} 剂"
    fact = f"{label} · {given} · {clinic}"
    if (
        not 1 <= body.dose <= 99
        or not project
        or not clinic
        or " · " in project
        or not fact.isprintable()
        or len(fact) > 64
        or given.isoformat() != body.given
        or given.year < 1900
        or given > datetime.now(ZoneInfo("Asia/Shanghai")).date()
    ):
        raise HTTPException(422, "invalid_vaccination")
    for member, _, _, ticket, _ in scopes(db, actor, key):
        if not hmac.compare_digest(ticket.encode(), body.ticket.encode()):
            continue
        prior = prior_vaccinations(db, member, actor, key, label)
        entry_id = uuid5(actor, f"vaccination:{operation}")
        existing = db.get(GrowthEntry, entry_id)
        if existing:
            if (
                existing.activity != "vaccine"
                or existing.author != actor
                or existing.member_ref != member.member_ref
                or existing.fact != fact
            ):
                raise HTTPException(409, "growth_unavailable")
            return VaccinationResult(previous="")
        if prior:
            return VaccinationResult(previous="\n".join(prior))
        saved = db.scalar(
            insert(GrowthEntry)
            .values(
                entry_id=entry_id,
                member_ref=member.member_ref,
                author=actor,
                activity="vaccine",
                fact=fact,
            )
            .on_conflict_do_nothing()
            .returning(GrowthEntry.entry_id)
        )
        if not saved:
            raise HTTPException(409, "growth_unavailable")
        db.commit()
        return VaccinationResult(previous="")
    raise HTTPException(409, "growth_unavailable")


class ClinicInput(Model):
    ticket: str
    request_id: str
    revision: int
    day: str


def latest_clinic(db, ref):
    return db.scalar(
        select(ClinicChange)
        .where(ClinicChange.member_ref == ref)
        .order_by(ClinicChange.revision.desc())
        .limit(1)
    )


@router.post("/growth/clinic", operation_id="changeClinic")
def change_clinic(body: ClinicInput, request: Request, current: Current, db: DB) -> GrowthResult:
    actor = current[1].account_id
    try:
        operation = UUID(body.request_id)
        day = date.fromisoformat(body.day) if body.day else None
    except ValueError:
        raise HTTPException(422, "invalid_clinic") from None
    if day and (day.isoformat() != body.day or day.year < 1900):
        raise HTTPException(422, "invalid_clinic")
    for member, _, _, ticket, _ in scopes(db, actor, request.app.state.key):
        if not hmac.compare_digest(ticket.encode(), body.ticket.encode()):
            continue
        ref = member.member_ref
        latest = latest_clinic(db, ref)
        if body.revision == (latest.revision if latest else 0) and day != (
            latest.day if latest else None
        ):
            db.execute(
                insert(ClinicChange)
                .values(
                    member_ref=ref,
                    revision=body.revision + 1,
                    author=actor,
                    operation=operation,
                    day=day,
                )
                .on_conflict_do_nothing()
            )
        saved = db.scalar(
            select(ClinicChange).where(
                ClinicChange.author == actor, ClinicChange.operation == operation
            )
        )
        if (
            saved
            and saved.member_ref == ref
            and saved.revision == body.revision + 1
            and saved.day == day
        ):
            db.commit()
            return GrowthResult(saved=True)
        break
    raise HTTPException(409, "growth_unavailable")


class ToothInput(ClinicInput):
    event: str = ""
    source: str
    position: str


def tooth_chart(db, ref):
    # 更正沿用原牙的路径，释放后再用的牙位从空历史开始。
    chart = {}
    paths = {}
    revision = 0
    for row in db.scalars(
        select(ToothChange).where(ToothChange.member_ref == ref).order_by(ToothChange.revision)
    ):
        if row.event == "milk":
            if row.source:
                del chart[row.source]
            paths[row.position] = paths.pop(row.source) if row.source else []
            chart[row.position] = row
        paths[row.position].append(row)
        revision = row.revision
    return chart, revision, paths


def valid_transition(body, paths, day):
    if not body.source:
        return not body.event and body.position not in paths
    if body.source not in paths:
        return False
    last = paths[body.source][-1]
    if not body.event:
        return last.event == "milk" and (body.position == body.source or body.position not in paths)
    return (
        body.source == body.position
        and day >= last.day
        and (last.event, body.event) in {("milk", "loss"), ("loss", "permanent")}
    )


@router.post("/growth/tooth", operation_id="saveTooth")
def save_tooth(body: ToothInput, request: Request, current: Current, db: DB) -> GrowthResult:
    actor = current[1].account_id
    try:
        operation = UUID(body.request_id)
        day = date.fromisoformat(body.day)
    except ValueError:
        raise HTTPException(422, "invalid_tooth") from None
    if (
        day.isoformat() != body.day
        or day.year < 1900
        or day > datetime.now(ZoneInfo("Asia/Shanghai")).date()
        or body.event not in ("", "loss", "permanent")
        or not re.fullmatch("[UL][LR][1-5]", body.position)
    ):
        raise HTTPException(422, "invalid_tooth")
    for member, _, _, ticket, _ in scopes(db, actor, request.app.state.key):
        if not hmac.compare_digest(ticket.encode(), body.ticket.encode()):
            continue
        ref = member.member_ref
        _, revision, paths = tooth_chart(db, ref)
        event = body.event or "milk"
        # 同一张图每版只追加一次。旧回执只核对原操作，不回写当前位置。
        if revision == body.revision and valid_transition(body, paths, day):
            db.execute(
                insert(ToothChange)
                .values(
                    event=event,
                    member_ref=ref,
                    revision=revision + 1,
                    author=actor,
                    operation=operation,
                    source=body.source,
                    position=body.position,
                    day=day,
                )
                .on_conflict_do_nothing()
            )
        saved = db.scalar(
            select(ToothChange).where(
                ToothChange.author == actor, ToothChange.operation == operation
            )
        )
        if (
            saved
            and saved.member_ref == ref
            and saved.revision == body.revision + 1
            and saved.event == event
            and saved.source == body.source
            and saved.position == body.position
            and saved.day == day
        ):
            db.commit()
            return GrowthResult(saved=True)
        break
    raise HTTPException(409, "growth_unavailable")


class ReadingInput(Model):
    ticket: str
    request_id: str
    quote: str = ""


@router.post("/growth/reading", operation_id="finishReading")
def finish_reading(body: ReadingInput, request: Request, current: Current, db: DB) -> GrowthResult:
    actor = current[1].account_id
    quote = body.quote.strip()
    if len(quote) > 40 or not quote.isprintable():
        raise HTTPException(422, "invalid_reading")
    try:
        operation = UUID(body.request_id)
    except ValueError:
        raise HTTPException(422, "invalid_reading") from None
    for member, _, _, ticket, _ in scopes(db, actor, request.app.state.key):
        if not hmac.compare_digest(ticket.encode(), body.ticket.encode()):
            continue
        # 卡片固定，孩子由档案确定，记录人只取登录身份。
        fact = "亲子共读 · 猜猜下一页" + (f" · 孩子说「{quote}」" if quote else "")
        entry_id = uuid5(actor, f"reading:{operation}")
        values = {
            "entry_id": entry_id,
            "member_ref": member.member_ref,
            "author": actor,
            "activity": "read",
            "fact": fact,
        }
        db.execute(
            insert(GrowthEntry).values(**values).on_conflict_do_nothing(index_elements=["entry_id"])
        )
        row = db.get(GrowthEntry, entry_id)
        if any(getattr(row, k) != v for k, v in values.items()):
            raise HTTPException(409, "growth_unavailable")
        db.commit()
        return GrowthResult(saved=True)
    raise HTTPException(409, "growth_unavailable")
