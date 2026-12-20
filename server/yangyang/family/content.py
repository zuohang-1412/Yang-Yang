"""每个成年成员在本家拥有一条虚构春游记录，授权绑定本次入家身份。"""

import json
from typing import Literal
from uuid import UUID

from fastapi import APIRouter, HTTPException, Response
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


class ContentRow(Pair):
    home: str
    name: str
    outgoing: bool
    permissions: str


class ContentList(Model):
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


@router.get("/content", operation_id="contentList")
def content_list(current: Current, db: DB) -> ContentList:
    items = []
    for me in db.scalars(select(M).where(M.person_id == current[2].person_id)):
        if not adult(db, me):
            continue
        for other in members(db, me.family_id):
            if other == me or not adult(db, other):
                continue
            for owner, target in [(me, other), (other, me)]:
                rights = owner.sample.get(str(target.member_ref), [])
                if owner == me or rights:
                    items.append(
                        ContentRow(
                            family_id=me.family_id,
                            creator=owner.member_ref,
                            recipient=target.member_ref,
                            home=db.get(Family, me.family_id).name,
                            name=db.get(Person, other.person_id).nickname,
                            outgoing=owner == me,
                            permissions=",".join(rights),
                        )
                    )
    return ContentList(items=items)


@router.post("/content", operation_id="contentAction")
def content_action(body: ContentAction, current: Current, db: DB) -> ContentResult:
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
    data = owner.sample.copy()
    rights = set(data.get(ref, []))
    key = body.key
    if body.mode != "use":
        if key not in KEYS:
            raise unavailable
        if body.mode == "allow":
            rights.add(key)
        else:
            rights.discard(key)
        data[ref] = sorted(rights)
        result = "已授权" if body.mode == "allow" else "已撤销"
    else:
        if key not in rights:
            raise unavailable
        title = data.get("title", "春游")
        original = f"原件 · {title} · 湖边野餐"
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
        elif key == "edit":
            data["title"] = "春日出游"
            result = "已改名为春日出游"
        elif key == "record":
            data["note"] = "看见白鹭"
            result = "已代记看见白鹭"
        else:
            # 本地模拟收件箱，不生成可复用的原件链接。
            target.sample = target.sample | {key: f"摘要 · {title}" if key == "share" else original}
            result = (
                "已分享摘要到本人模拟收件箱" if key == "share" else "已转交副本到本人模拟收件箱"
            )
    if data != owner.sample:
        owner.sample = data
    db.commit()
    return ContentResult(result=result)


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
