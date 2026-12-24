"""每个成年成员在本家拥有一条虚构春游记录，授权绑定本次入家身份。"""

import json
from datetime import UTC, datetime, timedelta
from hashlib import sha256
from typing import Literal
from uuid import UUID

from fastapi import APIRouter, HTTPException, Response
from pydantic import Field
from sqlalchemy import select

from yangyang.identity.api import DB, Current
from yangyang.identity.models import Person
from yangyang.identity.schema import Model, Problem

from .admin import adult, members
from .models import Family
from .models import Membership as M

router = APIRouter(prefix="/v1", responses={n: {"model": Problem} for n in (401, 404, 422)})
KEYS = ["view", "react", "record", "edit", "download", "share", "export", "transfer"]


class Pair(Model):
    family_id: UUID
    creator: UUID
    recipient: UUID


class Selection(Pair):
    asset: Literal["spring", "group", "home"]


class Batch(Model):
    items: list[Selection] = Field(min_length=1, max_length=200)
    key: str
    mode: Literal["allow", "deny", "use", "preview"]


class Grant(Model):
    key: str
    revision: int


class Pending(Selection):
    key: Literal["share", "transfer", "export"]
    revision: int


class ContentRow(Selection):
    record_text: str
    record_version: int
    scope: str
    affected: int
    album: str
    home: str
    name: str
    outgoing: bool
    grants: list[Grant]
    permissions: str
    approvals: str


class TrashEntry(Model):
    family_id: UUID
    creator: UUID
    home: str
    asset: str
    text: str
    moved: str
    expires: str
    version: int


class ContentList(Model):
    trash: list[TrashEntry]
    items: list[ContentRow]


class ContentAction(Pair):
    key: Literal[
        "view",
        "react",
        "record",
        "edit",
        "download",
        "share",
        "export",
        "transfer",
    ]
    mode: Literal["allow", "deny", "use"]


class ContentResult(Model):
    result: str


def impact(data, refs, asset):
    grants = [
        (ref, sorted(effective(data, ref, asset)), [revision(data, ref, k) for k in KEYS])
        for ref in sorted(refs)
    ]
    return sha256(json.dumps(grants).encode()).hexdigest(), sum(bool(g[1]) for g in grants)


def erase(owner, asset, reason):
    # Spring shares its container with independent works and operation receipts.
    data = owner.sample if asset == "spring" else owner.sample[asset]
    marker = {"erased": reason, "record_version": data["record_version"] + 1}
    if asset == "spring":
        owner.sample = marker | {
            k: v
            for k, v in data.items()
            if k in ("group", "home")
            or k.startswith("operation:")
            or k.endswith(("share", "transfer"))
        }
    else:
        owner.sample = owner.sample | {asset: marker}


@router.get("/content", operation_id="contentList")
def content_list(current: Current, db: DB) -> ContentList:
    items = []
    trash = []
    for me in db.scalars(
        select(M)
        .where(M.person_id == current[2].person_id)
        .order_by(M.member_ref)
        .with_for_update()
    ):
        if not adult(db, me):
            continue
        family = [m for m in members(db, me.family_id) if m != me and adult(db, m)]
        refs = [str(m.member_ref) for m in family]
        for asset in ("spring", "group", "home"):
            data = me.sample if asset == "spring" else me.sample.get(asset, {})
            if "trashed_at" in data:
                if datetime.now(UTC) >= datetime.fromisoformat(data["expires_at"]):
                    erase(me, asset, "expired")
                    continue
                trash.append(
                    TrashEntry(
                        family_id=me.family_id,
                        creator=me.member_ref,
                        home=db.get(Family, me.family_id).name,
                        asset=asset,
                        text=data.get("description", "一起阅读" if asset == "home" else "一起出游"),
                        moved=data["trashed_at"],
                        expires=data["expires_at"],
                        version=data["record_version"],
                    )
                )
        for other in family:
            for owner, target in [(me, other), (other, me)]:
                for asset in ("spring", "group", "home"):
                    data = owner.sample if asset == "spring" else owner.sample.get(asset, {})
                    if "trashed_at" in data or "erased" in data:
                        continue
                    ref = str(target.member_ref)
                    scope, count = impact(data, refs, asset) if owner == me else ("", 0)
                    rights = effective(data, ref, asset)
                    if owner == me or rights:
                        items.append(
                            ContentRow(
                                family_id=me.family_id,
                                scope=scope,
                                affected=count,
                                creator=owner.member_ref,
                                recipient=target.member_ref,
                                asset=asset,
                                record_text=data.get(
                                    "description", "一起阅读" if asset == "home" else "一起出游"
                                )
                                if owner == me or "view" in rights
                                else "",
                                record_version=data.get("record_version", 0)
                                if owner == me or "view" in rights
                                else 0,
                                album="居家" if asset == "home" else "出游",
                                home=db.get(Family, me.family_id).name,
                                name=db.get(Person, other.person_id).nickname,
                                outgoing=owner == me,
                                grants=[
                                    Grant(key=k, revision=revision(data, ref, k))
                                    for k in sorted(rights)
                                ],
                                permissions=",".join(sorted(rights)),
                                approvals=",".join(data.get("approvals:" + ref, []))
                                if owner == me
                                else "",
                            )
                        )
    db.commit()
    return ContentList(items=items, trash=trash)


@router.post("/content", operation_id="contentAction")
def content_action(body: ContentAction, current: Current, db: DB) -> ContentResult:
    result = apply_action(body, current, db, "spring")
    db.commit()
    return ContentResult(result=result)


GUARDED = {"share", "export", "transfer"}


def effective(data, ref, asset):
    rights = set(data.get(ref, []))
    if asset == "group":
        approvals = data.get("approvals:" + ref, [])
        for key in GUARDED:
            if any(person + key not in approvals for person in "甲乙"):
                rights.discard(key)
    return rights


@router.post("/content/batch", operation_id="batchContent")
def batch_content(body: Batch, current: Current, db: DB) -> ContentResult:
    first = body.items[0]
    if (
        body.key not in KEYS
        or len({(i.recipient, i.asset) for i in body.items}) != len(body.items)
        or any(i.family_id != first.family_id or i.creator != first.creator for i in body.items)
    ):
        raise HTTPException(422, "invalid_selection")
    results = []
    for item in body.items:
        action = ContentAction(
            family_id=item.family_id,
            creator=item.creator,
            recipient=item.recipient,
            key=body.key,
            mode=body.mode if body.mode in ("allow", "deny", "use") else "deny",
        )
        results.append(apply_action(action, current, db, item.asset, body.mode))
    db.commit()
    return ContentResult(result="\n".join(results))


def revision(data, ref, key):
    return data.get(f"revision:{ref}:{key}", 0)


def revoke(data, ref, key):
    rights = set(data.get(ref, []))
    if key in rights:
        data[f"revision:{ref}:{key}"] = revision(data, ref, key) + 1
        data[ref] = sorted(rights - {key})


@router.post("/content/pending", operation_id="sendPending")
def send_pending(body: Pending, current: Current, db: DB) -> ContentResult:
    action = ContentAction(
        family_id=body.family_id,
        creator=body.creator,
        recipient=body.recipient,
        key=body.key,
        mode="use",
    )
    result = apply_action(action, current, db, body.asset, expected=body.revision)
    db.commit()
    return ContentResult(result=result)


class RecordEdit(Selection):
    operation: UUID
    text: str = Field(min_length=1, max_length=500)
    version: int
    edit_revision: int
    view_revision: int


@router.post("/content/edit", operation_id="editRecord")
def edit_record(body: RecordEdit, current: Current, db: DB) -> ContentResult:
    if not current[0].trusted:
        raise HTTPException(409, "trusted_device_required")
    if not body.text.strip():
        raise HTTPException(422, "empty_record")
    action = ContentAction(
        family_id=body.family_id,
        creator=body.creator,
        recipient=body.recipient,
        key="edit",
        mode="use",
    )
    result = apply_action(action, current, db, body.asset, expected=body.edit_revision, edit=body)
    db.commit()
    return ContentResult(result=result)


class RestoreRecord(Model):
    family_id: UUID
    creator: UUID
    asset: Literal["spring", "group", "home"]
    version: int


class EraseRecord(RestoreRecord):
    reason: Literal["permanent", "legal", "withdraw"]


@router.post("/content/erase", operation_id="eraseRecord")
def erase_record(body: EraseRecord, current: Current, db: DB) -> ContentResult:
    return process_trash(body, current, db)


@router.post("/content/restore", operation_id="restoreRecord")
def restore_record(body: RestoreRecord, current: Current, db: DB) -> ContentResult:
    return process_trash(body, current, db)


def process_trash(body, current, db):
    if not current[0].trusted:
        raise HTTPException(409, "trusted_device_required")
    unavailable = HTTPException(404, "content_unavailable")
    db.get(Family, body.family_id, with_for_update=True)
    owner = db.scalar(
        select(M)
        .where(M.family_id == body.family_id, M.member_ref == body.creator)
        .with_for_update()
    )
    if not owner or owner.person_id != current[2].person_id or not adult(db, owner):
        raise unavailable
    nested = body.asset != "spring"
    data = owner.sample.get(body.asset, {}).copy() if nested else owner.sample.copy()
    if "trashed_at" not in data or data.get("record_version") != body.version:
        raise unavailable
    if isinstance(body, EraseRecord):
        erase(owner, body.asset, body.reason)
        db.commit()
        return ContentResult(result="已永久清除原件，无法收回他人已另存的副本")
    if datetime.now(UTC) >= datetime.fromisoformat(data["expires_at"]):
        raise unavailable
    # Also clear grants left by earlier clients, including dormant member references.
    for ref in list(data):
        if ref.startswith("approvals:"):
            del data[ref]
        elif isinstance(data[ref], list):
            for key in KEYS:
                revoke(data, ref, key)
    del data["trashed_at"], data["expires_at"]
    data["record_version"] = body.version + 1
    owner.sample = owner.sample | {body.asset: data} if nested else data
    db.commit()
    return ContentResult(result="已恢复原件，未恢复分享")


class RecordDelete(Selection):
    trash_days: Literal[0, 7, 30] = 0
    version: int
    local_only: bool
    scope: str
    view_revision: int


@router.post("/content/delete", operation_id="deleteRecord")
def delete_record(body: RecordDelete, current: Current, db: DB) -> ContentResult:
    if not current[0].trusted:
        raise HTTPException(409, "trusted_device_required")
    action = ContentAction(
        family_id=body.family_id,
        creator=body.creator,
        recipient=body.recipient,
        key="view",
        mode="use" if body.local_only else "deny",
    )
    result = apply_action(action, current, db, body.asset, deletion=body)
    db.commit()
    return ContentResult(result=result)


def apply_action(body, current, db, asset, mode=None, expected=None, edit=None, deletion=None):
    mode = mode or body.mode
    unavailable = HTTPException(404, "content_unavailable")
    db.get(Family, body.family_id, with_for_update=True)
    pair = {
        m.member_ref: m
        for m in db.scalars(
            select(M)
            .where(M.family_id == body.family_id, M.member_ref.in_([body.creator, body.recipient]))
            .order_by(M.member_ref)
            .with_for_update()
        )
    }
    if len(pair) != 2 or not all(adult(db, m) for m in pair.values()):
        raise unavailable
    owner, target = pair[body.creator], pair[body.recipient]
    actor = target if body.mode == "use" else owner
    if actor.person_id != current[2].person_id:
        raise unavailable
    ref = str(target.member_ref)
    nested = asset != "spring"
    data = owner.sample.get(asset, {}).copy() if nested else owner.sample.copy()
    if nested:
        data.setdefault("title", "甲乙合影" if asset == "group" else "居家阅读")
    rights = set(data.get(ref, []))
    key = body.key
    if "trashed_at" in data or "erased" in data:
        raise unavailable
    if mode == "preview":
        return ",".join(sorted(effective(data, ref, asset)))
    if deletion:
        if data.get("record_version", 0) != deletion.version:
            raise unavailable
        if deletion.local_only:
            if (
                "view" not in effective(data, ref, asset)
                or revision(data, ref, "view") != deletion.view_revision
            ):
                raise unavailable
            for right in rights:
                revoke(data, ref, right)
            result = "已从我这里移除"
        else:
            refs = [
                str(m.member_ref)
                for m in members(db, body.family_id)
                if m != owner and adult(db, m)
            ]
            if impact(data, refs, asset)[0] != deletion.scope:
                raise unavailable
            now = datetime.now(UTC)
            data["trashed_at"] = now.isoformat()
            data["expires_at"] = (now + timedelta(days=deletion.trash_days or 30)).isoformat()
            data["record_version"] = deletion.version + 1
            result = "共同记录已移入回收站"
    elif body.mode != "use":
        if key not in KEYS:
            raise unavailable
        if body.mode == "allow":
            rights.add(key)
            data[ref] = sorted(rights)
            if key not in effective(data, ref, asset):
                raise HTTPException(422, "missing_approval")
        else:
            revoke(data, ref, key)
        result = "已授权" if body.mode == "allow" else "已撤销"
    else:
        if key not in effective(data, ref, asset) or (
            expected is not None and expected != revision(data, ref, key)
        ):
            raise unavailable
        title = data.get("title", "春游")
        detail = "睡前故事" if asset == "home" else "湖边野餐"
        original = f"原件 · {title} · {detail}"
        if key == "view":
            result = f"预览 · {title}"
        elif key == "download":
            result = original
        elif key == "export":
            result = json.dumps(
                {"title": title, "note": data.get("note", ""), "likes": data.get("likes", 0)},
                ensure_ascii=False,
            )
        elif key == "react":
            data["likes"] = data.get("likes", 0) + 1
            result = f"已点赞 · {data['likes']}"
        elif edit is not None:
            if "view" not in rights or revision(data, ref, "view") != edit.view_revision:
                raise unavailable
            # Membership is locked and scoped to the authenticated actor and family.
            operation = f"operation:{current[0].account_id}:{edit.operation}"
            fingerprint = sha256(edit.model_dump_json().encode()).hexdigest()
            previous = target.sample.get(operation)
            if previous:
                if previous["hash"] != fingerprint:
                    raise unavailable
                return previous["result"]
            if data.get("record_version", 0) != edit.version:
                raise unavailable
            data["description"] = edit.text.strip()
            data["record_version"] = edit.version + 1
            result = "共同记录已修改"
            target.sample = target.sample | {
                operation: {
                    "hash": fingerprint,
                    "result": result,
                    "device": current[0].device,
                    "version": edit.version + 1,
                }
            }
        elif key == "edit":
            data["title"] = {"group": "春日合影", "spring": "春日出游", "home": "亲子阅读"}[asset]
            result = "已改名为" + data["title"]
        elif key == "record":
            data["note"] = "一起读书" if asset == "home" else "看见白鹭"
            result = "已代记" + data["note"]
        else:
            # 本地模拟收件箱，不生成可复用的原件链接。
            target.sample = target.sample | {
                (asset + key if nested else key): f"摘要 · {title}" if key == "share" else original
            }
            result = (
                "已分享摘要到本人模拟收件箱" if key == "share" else "已转交副本到本人模拟收件箱"
            )
    if nested:
        data = owner.sample | {asset: data}
    if data != owner.sample:
        owner.sample = data
    db.flush()
    return result


# 固定资源地址只用于定位。每次请求都以当前会话重新执行同一授权检查。
FILE_PATH = "/content/{family_id}/{creator}/{recipient}/"
FILE_OPTIONS = {
    "response_class": Response,
    "openapi_extra": {"x-attachment": True},
    "responses": {
        200: {
            "content": {
                "application/octet-stream": {"schema": {"type": "string", "format": "binary"}}
            }
        }
    },
}


@router.get(FILE_PATH + "original", operation_id="originalFile", **FILE_OPTIONS)
@router.get(FILE_PATH + "album/item", operation_id="albumFile", **FILE_OPTIONS)
def original_file(
    family_id: UUID, creator: UUID, recipient: UUID, current: Current, db: DB
) -> Response:
    action = ContentAction(
        family_id=family_id, creator=creator, recipient=recipient, key="download", mode="use"
    )
    return Response(
        content_action(action, current, db).result,
        media_type="application/octet-stream",
        headers={"Content-Disposition": 'attachment; filename="spring.txt"'},
    )


@router.get(FILE_PATH + "export", operation_id="exportFile", **FILE_OPTIONS)
def export_file(
    family_id: UUID, creator: UUID, recipient: UUID, current: Current, db: DB
) -> Response:
    action = ContentAction(
        family_id=family_id, creator=creator, recipient=recipient, key="export", mode="use"
    )
    return Response(
        content_action(action, current, db).result,
        media_type="application/octet-stream",
        headers={"Content-Disposition": 'attachment; filename="spring.json"'},
    )


class ExitQuery(Model):
    section: Literal["personal", "family"]
    stamp: str = Field(max_length=64)
    item: str = Field(max_length=128)


class ExitEntry(Model):
    item: str
    kind: str
    checksum: str
    size: int


class ExitBatch(Model):
    owner: str
    stamp: str
    entries: list[ExitEntry]
    body: str


@router.post("/service-exit", operation_id="serviceExit")
def service_exit(query: ExitQuery, current: Current, db: DB) -> ExitBatch:
    """Read-only. Rebuild from live rights even for retries and final checks."""
    from yangyang.identity.api import cloud_owner
    from yangyang.identity.models import CloudSample
    from yangyang.timeline import archive_texts

    from .expenses import books
    from .life import life_board

    account = cloud_owner(current)
    files = {}

    def add(item, kind, data, epoch=0):
        value = (
            data if isinstance(data, str) else json.dumps(data, ensure_ascii=False, sort_keys=True)
        )
        raw = value.encode()
        entry = ExitEntry(item=item, kind=kind, checksum=sha256(raw).hexdigest(), size=len(raw))
        files[item] = (entry, value, epoch)

    if query.section == "personal":
        add("profile", "个人资料", {"昵称": current[2].nickname, "账号": account.public_id})
        for gift in archive_texts(current, db).texts:
            add(
                "gift-" + gift.copy_id,
                "成长礼",
                "" if gift.missing else gift.model_dump(mode="json"),
            )
        for me in db.scalars(select(M).where(M.person_id == current[2].person_id)):
            if adult(db, me):
                for event in me.calendar.get("edit", {}).get("events", []):
                    key = sha256(str(event["key"]).encode()).hexdigest()
                    add(
                        f"event-{me.member_ref}-{key}",
                        "本人日程",
                        {k: event[k] for k in ("title", "place", "start", "end", "day", "book")},
                    )
        for book in books(current, db).books:
            for field in ("entries", "refunds", "reviews", "splits", "settlements"):
                for record in getattr(book, field):
                    if record.author == book.owner:
                        add(
                            f"{field}-{record.operation}",
                            "本人账目",
                            record.model_dump(mode="json"),
                        )
        for sample in db.scalars(
            select(CloudSample).where(CloudSample.owner == account.account_id)
        ):
            add(f"cloud-{sample.sample}", "隔离样本" if sample.held else "云样本", sample.content)
    else:
        homes = select(M.family_id).where(M.person_id == current[2].person_id)
        rows = db.scalars(
            select(M)
            .where(M.family_id.in_(homes))
            .order_by(M.member_ref)
            .with_for_update(read=True)
        ).all()
        refs = {
            m.family_id: str(m.member_ref)
            for m in rows
            if m.person_id == current[2].person_id and adult(db, m)
        }
        for m in rows:
            ref = refs.get(m.family_id)
            if not ref or not adult(db, m):
                continue
            own = str(m.member_ref) == ref
            for asset, title in (("spring", "春游"), ("home", "居家阅读"), ("group", "甲乙合影")):
                data = m.sample if asset == "spring" else m.sample.get(asset, {})
                if "trashed_at" in data or "erased" in data:
                    continue
                if own and asset == "group":
                    continue
                if not own and "export" not in effective(data, ref, asset):
                    continue
                add(
                    f"{m.member_ref}-{asset}",
                    "本人家庭素材" if own else "获准导出",
                    {
                        "family": str(m.family_id),
                        "title": data.get("title", title),
                        "note": data.get("note", ""),
                        "likes": data.get("likes", 0),
                    },
                    (ref, revision(data, ref, "export")),
                )
        for row in life_board(current, db).items:
            if row.incoming:
                continue
            key = f"{row.family}-{row.record}"
            add(
                key,
                "本人分享引用",
                {"family": str(row.family), "record": str(row.record), "version": row.version},
            )
    entries = [files[key][0] for key in sorted(files)]
    stamp = sha256(
        json.dumps(
            [
                account.public_id,
                query.section,
                [(e.model_dump(), files[e.item][2]) for e in entries],
            ],
            sort_keys=True,
        ).encode()
    ).hexdigest()
    if (query.stamp or query.item) and (
        query.stamp != stamp or (query.item and query.item not in files)
    ):
        raise HTTPException(409, "exit_changed")
    return ExitBatch(
        owner=account.public_id,
        stamp=stamp,
        entries=entries,
        body=files[query.item][1] if query.item else "",
    )
