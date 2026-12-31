"""Closed test rooms only. Group content never enters the experience index."""

from copy import deepcopy
from datetime import UTC, datetime
from uuid import uuid4

from fastapi import HTTPException

from .moderation import locked_room, membership
from .schema import Model


class InterestCommand(Model):
    group: str = ""
    action: str
    target: str = ""
    topic: str = ""
    ticket: str = ""
    revision: int = 0


class InterestChoice(InterestCommand):
    pass


class InterestOption(Model):
    label: str
    request: InterestChoice


class CircleBoard(Model):
    summary: str
    options: list[InterestOption]


def banned(room, actor):
    return next(
        (
            e["action"] == "封禁"
            for e in reversed(room.events)
            if e["action"] in ("封禁", "解封") and room.items[e["item"]][0] == actor
        ),
        False,
    )


def board(room, actor):
    if banned(room, actor):
        return CircleBoard(summary="已停用", options=[])
    rows = []
    options = []
    for name, g in room.groups.items():
        members = g["members"]
        invites = g["invites"]
        ticket = members.get(actor) or invites.get(actor)
        if not ticket:
            continue

        def offer(action, topic="", target="", name=name, ticket=ticket, g=g):
            options.append(
                InterestOption(
                    label=action + (" " + target if target else ""),
                    request=InterestChoice(
                        group=name,
                        action=action,
                        target=target,
                        topic=topic,
                        ticket=ticket,
                        revision=g["revision"],
                    ),
                )
            )

        if actor not in members:
            rows.append(name + " · 待回应")
            offer("接受")
            offer("拒绝")
            continue
        admin = g["manager"] == actor
        staff = room.roster[actor]["role"] == "reviewer"
        rows.append(name + " · " + ("组长" if admin else "审核员" if staff else "成员"))
        if admin:
            for target, profile in room.roster.items():
                if (
                    profile
                    and profile["role"] == "member"
                    and target not in members
                    and not banned(room, target)
                ):
                    offer("取消邀请" if target in invites else "邀请", target=target)
        offer("退出小组")
        for key, t in sorted(g["topics"].items(), key=lambda pair: not pair[1]["pin"]):
            mine = t["author"] == actor
            status = t["status"]
            if status in ("删除", "撤回"):
                continue
            if status == "保护停显":
                if staff and not mine:
                    rows.append(key + " · 保护停显")
                    offer("下架", key)
                    offer("删除", key)
                if mine:
                    offer("撤回", key)
                continue
            if actor in t["blocks"]:
                offer("取消屏蔽", key)
                continue
            if status != "已审" and not (mine or staff):
                continue
            rows.append(
                ("置顶 · " if t["pin"] else "")
                + key
                + " · "
                + status
                + (" · " + t["text"] if status != "下架" else "")
            )
            if mine:
                offer("撤回", key)
            if staff and not mine:
                if status == "待审":
                    offer("审核通过", key)
                if status != "下架":
                    offer("下架", key)
                offer("删除", key)
                if t["cases"]:
                    rows.append("待处理 · " + "、".join(sorted(set(t["cases"].values()))))
                    if status == "已审":
                        offer("复核维持", key)
            if status == "已审":
                if admin:
                    offer("取消置顶" if t["pin"] else "置顶", key)
                if not mine and not staff:
                    offer("屏蔽", key)
                    for kind in ("举报", "投诉", "未成年人风险"):
                        if actor + kind not in t["cases"]:
                            offer(kind, key)
                        else:
                            rows.append(kind + "已受理")
    return CircleBoard(summary="\n".join(rows) or "暂无小组或邀请", options=options)


def resolve(t, action, operator):
    for case in t.get("history", []):
        if not case.get("result"):
            case.update(result=action, operator=operator, closed=datetime.now(UTC).isoformat())
    t["cases"].clear()


def depart(g, actor, roster, reason="退出"):
    g["members"].pop(actor, None)
    g["invites"].pop(actor, None)
    close = g["manager"] == actor or not any(roster[k]["role"] == "reviewer" for k in g["members"])
    if close:
        g["invites"].clear()
        g["members"].clear()
        g.setdefault("closed", reason)
    for t in g["topics"].values():
        if actor in t["blocks"]:
            t["blocks"].remove(actor)
        if reason == "注销":
            for case in t.get("history", []):
                for field in ("actor", "operator"):
                    if case.get(field) == actor:
                        case[field] = "已注销"
            t["cases"] = {(uuid4().hex if k == actor + v else k): v for k, v in t["cases"].items()}
        if close or t["author"] == actor:
            resolve(t, "封存" if close else reason, "系统")
            t["pin"] = False
            if t["author"] == actor and t["status"] != "删除":
                t.update(status="撤回", text="")
    g["revision"] += 1


def restrict(room, owner, reason):
    data = deepcopy(room.groups)
    for g in data.values():
        if reason in ("封禁", "注销"):
            depart(g, owner, room.roster, reason)
        else:
            for t in g["topics"].values():
                if t["author"] == owner and t["status"] in ("已审", "待审"):
                    t.update(status="保护停显", pin=False)
                    g["revision"] += 1
    room.groups = data


def groups(db, account, req):
    room = locked_room(db, account)
    actor = membership(room, account)
    current = board(room, actor)
    if req.action == "查看":
        return current
    data = deepcopy(room.groups)
    g = data.get(req.group)
    if not g or req.ticket not in (g["members"].get(actor), g["invites"].get(actor)):
        raise HTTPException(409 if g and req.revision < g["revision"] else 403, "expired")
    if req.revision != g["revision"]:
        raise HTTPException(409, "expired")
    if not any(x.request.model_dump() == req.model_dump() for x in current.options):
        raise HTTPException(403, "restricted")
    action = req.action
    if action == "邀请":
        g["invites"][req.target] = uuid4().hex
    elif action == "取消邀请":
        del g["invites"][req.target]
    elif action in ("接受", "拒绝"):
        del g["invites"][actor]
        if action == "接受":
            g["members"][actor] = uuid4().hex
    elif action == "退出小组":
        depart(g, actor, room.roster)
    else:
        t = g["topics"][req.topic]
        if action in ("置顶", "取消置顶"):
            t["pin"] = action == "置顶"
        elif action == "屏蔽":
            t["blocks"].append(actor)
        elif action == "取消屏蔽":
            t["blocks"].remove(actor)
        elif action in ("举报", "投诉", "未成年人风险"):
            t["cases"][actor + action] = action
            t.setdefault("history", []).append(
                {
                    "id": uuid4().hex,
                    "actor": actor,
                    "kind": action,
                    "opened": datetime.now(UTC).isoformat(),
                }
            )
            if action == "未成年人风险":
                t.update(status="保护停显", pin=False)
        else:
            resolve(t, action, actor)
            if action != "复核维持":
                t.update(status="已审" if action == "审核通过" else action, pin=False)
            if action in ("删除", "撤回"):
                t["text"] = ""
    if action != "退出小组":
        g["revision"] += 1
    room.groups = data
    result = board(room, actor)
    db.commit()
    return result
