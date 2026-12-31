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
    action: Literal[
        "核对",
        "检索",
        "清除记录",
        "搜索",
        "我的收藏",
        "收藏",
        "取消",
        "详情",
        "提问",
        "回复",
        "追评",
    ]
    item: str = ""
    topic: Literal[
        "",
        "恋爱婚姻",
        "备孕孕期",
        "育儿",
        "好物",
        "家庭生活",
        "美食营养",
        "运动健身",
        "成长教育",
        "父母养老",
        "人生故事",
    ] = ""
    media: Literal["", "图文", "视频"] = ""
    generation: int = 0
    query: str = Field(default="", max_length=80, repr=False)
    message: str = Field(default="", max_length=500, repr=False)
    thread: str = ""
    picture: str = Field(default="", max_length=470000, repr=False)


class PostSummary(Model):
    key: str
    topic: str
    source: str
    kind: str
    content: str
    model: str = ""
    spec: str = ""


class Exchange(Model):
    key: str
    question: str
    answer: str


class PracticeDraft(Model):
    message: str
    picture: str


class SearchTerm(Model):
    term: str


class ExperienceView(Model):
    posts: list[PostSummary]
    version: int
    generation: int = 0
    history: list[SearchTerm] = Field(default=[], repr=False)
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
    state = room.discussion.get("search", {}).get(actor, {})
    generation = state.get("generation", 0)
    if body.action == "核对":
        return ExperienceView(posts=[], version=version, generation=generation)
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
                model=posts[k].get("model", ""),
                spec=posts[k].get("spec", ""),
                content=content,
                topic=posts[k]["topic"],
                source=posts[k]["source"],
                kind=room.items[k][2],
            )

    if action in ("检索", "搜索", "我的收藏", "清除记录"):
        terms = state.get("terms", [])
        query = body.query.strip()
        # The governance row lock serializes clears and explicit submissions.
        if body.generation == generation and (action == "清除记录" or (action == "搜索" and query)):
            if action == "清除记录":
                generation += 1
                terms = []
                query = ""
            else:
                terms = [query] + [t for t in terms if t.casefold() != query.casefold()][:9]
            data.setdefault("search", {})[actor] = {"generation": generation, "terms": terms}
        result = ExperienceView(
            posts=[],
            version=version,
            generation=generation,
            history=[SearchTerm(term=t) for t in terms],
        )
        for k in saved if action == "我的收藏" else posts:
            entry = summary(k)
            if action == "我的收藏":
                if not entry:
                    result.invalid += 1
                    continue
            else:
                if not entry or (body.topic and body.topic != entry.topic):
                    continue
                if body.media == "视频" and not posts[k]["clip"]:
                    continue
                if body.media == "图文" and (posts[k]["clip"] or not posts[k]["picture"]):
                    continue
                public = f"{entry.topic} {entry.kind} {entry.content} {entry.source} {entry.model} {entry.spec}"
                if query.casefold() not in public.casefold():
                    continue
            result.posts.append(entry)
        if data.get("search") != room.discussion.get("search"):
            room.discussion = data
            db.commit()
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
        generation=generation,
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
