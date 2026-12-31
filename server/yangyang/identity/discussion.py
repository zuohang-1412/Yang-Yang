"""Closed drill only. Public copies and private interactions share the governance lock."""

import base64
import io
from copy import deepcopy
from typing import Literal
from uuid import uuid4

from fastapi import HTTPException
from PIL import Image
from pydantic import Field

from .moderation import ModerationRequest, evaluate, locked_room, membership
from .schema import Model


class ExperienceRequest(Model):
    action: Literal["核对", "检索", "我的收藏", "收藏", "取消", "详情", "提问", "回复", "追评"]
    item: str = ""
    query: str = Field(default="", max_length=80)
    message: str = Field(default="", max_length=500, repr=False)
    thread: str = ""
    picture: str = Field(default="", max_length=470000, repr=False)


class PostSummary(Model):
    key: str
    topic: str
    source: str
    kind: str
    content: str


class Exchange(Model):
    key: str
    question: str
    answer: str


class PracticeDraft(Model):
    message: str
    picture: str


class ExperienceView(Model):
    posts: list[PostSummary]
    version: int
    invalid: int = 0
    saved: bool = False
    author: bool = False
    picture: str = ""
    clip: str = ""
    threads: list[Exchange] = Field(default=[])
    drafts: list[PracticeDraft] = Field(default=[])


def clean_photo(raw):
    try:
        with Image.open(
            io.BytesIO(base64.b64decode(raw, validate=True)), formats=["PNG", "JPEG"]
        ) as photo:
            if max(photo.size) > 1600:
                raise ValueError
            clean = photo.convert("RGB")
            clean.info.clear()
            out = io.BytesIO()
            clean.save(out, "JPEG", quality=82)
            return base64.b64encode(out.getvalue()).decode()
    except (ValueError, OSError, Image.DecompressionBombError):
        raise HTTPException(422, "picture") from None


def discuss(db, account, body):
    room = locked_room(db, account)
    actor = membership(room, account)
    version = len(room.events)
    if body.action == "核对":
        return ExperienceView(posts=[], version=version)
    data = deepcopy(room.discussion)
    posts = data.get("posts", {})
    saved = data.setdefault("saved", {}).setdefault(actor, [])
    item, action = body.item, body.action
    denied = HTTPException(403, "restricted")

    def summary(k):
        if k not in posts or k not in room.items:
            return None
        content = evaluate(
            db, room, account, ModerationRequest(item=k, action="查看", version=0)
        ).content
        if content:
            return PostSummary(
                key=k,
                content=content,
                topic=posts[k]["topic"],
                source=posts[k]["source"],
                kind=room.items[k][2],
            )

    if action in ("检索", "我的收藏"):
        result = ExperienceView(posts=[], version=version)
        for k in saved if action == "我的收藏" else posts:
            entry = summary(k)
            if not entry:
                if action == "我的收藏":
                    result.invalid += 1
            elif (
                action == "我的收藏"
                or body.query.strip().casefold()
                in f"{entry.topic} {entry.kind} {entry.content} {entry.source}".casefold()
            ):
                result.posts.append(entry)
        return result

    entry = summary(item)
    if not entry:
        raise denied
    owner = room.items[item][0]
    mine = owner == actor
    threads = data.setdefault("threads", {}).setdefault(item, [])
    drafts = data.setdefault("drafts", {}).setdefault(actor, {}).setdefault(item, [])
    message = body.message.strip()

    def enabled(reader):
        if not room.roster.get(reader):
            return False
        for e in reversed(room.events):
            if e["action"] in ("封禁", "解封") and room.items[e["item"]][0] == reader:
                return e["action"] == "解封"
        return True

    def participant(reader):
        if not enabled(reader):
            return False
        checked = set()
        for e in reversed(room.events):
            if e["action"] not in ("屏蔽", "取消屏蔽"):
                continue
            a = e["actor"]
            if a in checked or {a, room.items[e["item"]][0]} != {reader, owner}:
                continue
            if e["action"] == "屏蔽":
                return False
            checked.add(a)
        return True

    if action != "详情" and not enabled(actor):
        raise denied
    if action == "收藏" and item not in saved:
        saved.append(item)
    elif action == "取消" and item in saved:
        saved.remove(item)
    elif action in ("提问", "回复", "追评"):
        if action == "提问" and not participant(actor):
            raise denied
        if not message:
            raise HTTPException(422, "empty")
        if action == "提问":
            if mine:
                raise denied
            if not any(t["reader"] == actor and t["question"] == message for t in threads):
                threads.append(
                    {"reader": actor, "key": uuid4().hex, "question": message, "answer": ""}
                )
        elif action == "回复":
            t = next((t for t in threads if t["key"] == body.thread), None)
            if not mine or not t or not participant(t["reader"]):
                raise denied
            if t["answer"] and t["answer"] != message:
                raise HTTPException(409, "answered")
            t["answer"] = message
        else:
            if body.picture and entry.kind != "菜谱":
                raise HTTPException(422, "recipe_only")
            draft = {
                "message": message,
                "picture": clean_photo(body.picture) if body.picture else "",
            }
            if draft not in drafts:
                drafts.append(draft)
    if action != "详情":
        room.discussion = data
        db.commit()
    return ExperienceView(
        posts=[entry],
        version=version,
        author=mine,
        saved=item in saved,
        picture=posts[item]["picture"],
        clip=posts[item]["clip"],
        threads=[
            Exchange(key=t["key"], question=t["question"], answer=t["answer"])
            for t in threads
            if action in ("详情", "提问", "回复")
            and (mine or actor == t["reader"])
            and participant(t["reader"])
        ],
        drafts=drafts if action in ("详情", "追评") else [],
    )
