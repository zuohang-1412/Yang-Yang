"""Only explicitly provisioned test rooms. No family data or publishing route."""

import os
from copy import deepcopy
from typing import Literal

from fastapi import HTTPException
from sqlalchemy import func, select

from yangyang.access import stage

from .models import ModerationRoom
from .schema import Model


class Entry(Model):
    key: str
    kind: str


class ModerationRequest(Model):
    item: str
    reason: Literal[
        "",
        "未成年人风险",
        "隐私侵权",
        "内容不实",
        "复核无违规",
        "违反社区规则",
        "本人申请",
        "个人偏好",
    ] = ""
    action: Literal[
        "查看",
        "副本",
        "案件",
        "举报",
        "投诉",
        "屏蔽",
        "取消屏蔽",
        "下架",
        "申诉",
        "通过",
        "驳回",
        "封禁",
        "解封",
        "撤回",
        "删除",
        "维持展示",
    ]
    version: int


class ModerationView(Model):
    entries: list[Entry]
    key: str
    content: str
    history: str
    actions: str
    version: int
    role: str
    status: str


def record(db, room, actor, item, action, reason="账号注销"):
    room.events = [
        *room.events,
        {
            "actor": actor,
            "reason": reason,
            "case": f"M{room.id}-{item}",
            "item": item,
            "action": action,
            "time": db.scalar(select(func.clock_timestamp())).isoformat(),
        },
    ]


def erase_discussion(room, keys, departing=None):
    # Other readers retain only their own drafts and invalid bookmark references.
    data = deepcopy(room.discussion)
    for key in keys:
        data.get("posts", {}).pop(key, None)
        data.get("comments", {}).pop(key, None)
        data.get("threads", {}).pop(key, None)
    if departing:
        for messages in data.get("comments", {}).values():
            messages[:] = [c for c in messages if c["actor"] != departing]
        for field in ("saved", "drafts", "search", "preferences"):
            data.get(field, {}).pop(departing, None)
        for messages in data.get("threads", {}).values():
            messages[:] = [t for t in messages if t["reader"] != departing]
    room.discussion = data


def retire(db, account):
    for room in db.scalars(select(ModerationRoom).order_by(ModerationRoom.id).with_for_update()):
        actor = membership(room, account)
        if actor:
            from .groups import restrict

            restrict(room, actor, "注销")
            erase_discussion(room, [k for k, v in room.items.items() if v[0] == actor], actor)
            record(db, room, actor, "全部", "注销")
            room.roster = {**room.roster, actor: None}
            room.items = {
                k: [v[0], "", v[2]] if v[0] == actor else v for k, v in room.items.items()
            }


def membership(room, account):
    return next(
        (
            k
            for k, v in room.roster.items()
            if v and v["account"] == account.public_id and v["role"] in ("member", "reviewer")
        ),
        None,
    )


def locked_room(db, account):
    if stage() < 2 or os.getenv("YY_ENV") != "test" or os.getenv("YY_MODERATION_DRILL") != "1":
        raise HTTPException(404, "closed")
    room = next(
        (
            r
            for r in db.scalars(
                select(ModerationRoom).order_by(ModerationRoom.id).with_for_update()
            )
            if membership(r, account)
        ),
        None,
    )
    if stage() < 2:
        raise HTTPException(404, "closed")
    if not room:
        raise HTTPException(403, "restricted")
    return room


def moderate(db, account, body):
    return evaluate(db, locked_room(db, account), account, body)


def evaluate(db, room, account, body):
    actor = membership(room, account)
    item, action = body.item, body.action
    if not item and action == "查看":
        item = next(iter(room.items), "")
    if item not in room.items:
        raise HTTPException(404, "missing")
    owner, content, _ = room.items[item]
    staff = room.roster[actor]["role"] == "reviewer" and actor != owner
    mine = actor == owner

    def view():
        state = "展示中"
        protected = banned = blocked = participant = False
        history = []
        for n, e in enumerate(room.events, 1):
            a = e["action"]
            own = e["actor"] == actor
            if e["item"] == "全部":
                continue
            if room.items[e["item"]][0] != owner:
                continue
            if (
                e["item"] == item
                and a in ("举报", "投诉", "下架", "驳回")
                and e["reason"] == "未成年人风险"
            ):
                protected = True
            if a in ("封禁", "解封"):
                banned = a == "封禁"
            elif a in ("屏蔽", "取消屏蔽"):
                if not own:
                    continue
                blocked = a == "屏蔽"
            elif e["item"] != item:
                continue
            elif a in ("举报", "投诉"):
                participant |= own
                if e["reason"] == "未成年人风险":
                    state = "保护停显"
                if not (staff or own):
                    continue
            elif a in ("通过", "维持展示"):
                state = "展示中"
            else:
                state = a
            if staff or mine or own or participant:
                history.append(f"{e['case']} · {n} · {e['reason']} · {e['time'][:19]} UTC · {a}")
        visible = state == "展示中" and not (blocked or banned)
        allowed = []
        if room.roster[owner] is None:
            state = "已注销"
            visible = False
        elif staff:
            allowed.append("解封" if banned else "封禁")
            if state == "展示中":
                allowed.extend(["下架", "维持展示"])
            if state == "保护停显":
                allowed.append("下架")
            if state == "申诉":
                allowed.extend(["驳回"] if protected else ["通过", "驳回"])
        elif mine:
            if state == "撤回":
                allowed.append("删除")
            elif state != "删除":
                allowed.append("撤回")
                if state == "下架":
                    allowed.append("申诉")
        else:
            allowed.append("取消屏蔽" if blocked else "屏蔽")
            muted = next(
                (
                    e["action"] == "封禁"
                    for e in reversed(room.events)
                    if e["action"] in ("封禁", "解封") and room.items[e["item"]][0] == actor
                ),
                False,
            )
            if visible and not muted:
                allowed.extend(
                    a
                    for a in ("举报", "投诉")
                    if not any(
                        e["actor"] == actor and e["item"] == item and e["action"] == a
                        for e in room.events
                    )
                )
        return ModerationView(
            entries=[Entry(key=k, kind=v[2]) for k, v in room.items.items()],
            key=item,
            content=content if visible else "",
            history="\n".join(history),
            actions=" ".join(allowed),
            version=len(room.events),
            role="审核员" if staff else "作者" if mine else "成员",
            status=("可访问" if visible else "不可访问") + (" · 已屏蔽" if blocked else "")
            if not (staff or mine or participant)
            else state + (" · 已封禁" if banned else "") + (" · 已屏蔽" if blocked else ""),
        ), participant

    result, participant = view()
    if (
        action == "查看"
        or action == "副本"
        and result.content
        or action == "案件"
        and (staff or mine or participant)
    ):
        return result
    if action in ("副本", "案件"):
        raise HTTPException(403, "restricted")
    if body.version != result.version:
        if 0 <= body.version < result.version:
            e = room.events[body.version]
            if (e["actor"], e["item"], e["action"], e["reason"]) == (
                actor,
                item,
                action,
                body.reason,
            ):
                return result
        raise HTTPException(409, "refresh")
    if action not in result.actions.split():
        raise HTTPException(403, "restricted")
    if body.reason not in reasons(action):
        raise HTTPException(422, "reason_required")
    record(db, room, actor, item, action, body.reason)
    if action == "封禁" or body.reason == "未成年人风险":
        from .groups import restrict

        restrict(room, owner, "封禁" if action == "封禁" else body.reason)
    if action == "删除":
        erase_discussion(room, [item])
        room.items = {**room.items, item: [owner, "", room.items[item][2]]}

    result, _ = view()
    db.commit()
    return result


def reasons(action):
    if action in ("举报", "投诉"):
        return {"未成年人风险", "隐私侵权", "内容不实"}
    if action in ("屏蔽", "取消屏蔽"):
        return {"个人偏好"}
    if action in ("撤回", "删除", "申诉"):
        return {"本人申请"}
    if action in ("通过", "解封", "维持展示"):
        return {"复核无违规"}
    return {"违反社区规则", "未成年人风险", "隐私侵权"}
