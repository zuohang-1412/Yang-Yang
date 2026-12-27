"""Only live, explicitly shared items. Never enumerate a child's private archive."""

from hashlib import sha256

from fastapi import HTTPException, Response
from sqlalchemy import select

from yangyang.identity.api import DB, Current, lock_self
from yangyang.identity.models import Account, Person
from yangyang.identity.records import PrivateRecord
from yangyang.identity.schema import Model

from .allowance import ChorePeer, board, partners
from .annual import Selection
from .api import router
from .child_works import ChildWork, check_device, note
from .focus import StudyClock


class PrivacyGrant(Model):
    token: str
    kind: str
    title: str
    partner: ChorePeer


class PrivacyBoard(Model):
    grants: list[PrivacyGrant]


def live(db, current, response, lock=False):
    def grant(kind, key, revision, title, peer):
        # Keep identifiers and the clock's account-wide edit counter off the wire.
        token = sha256(f"{kind}/{key}/{revision}".encode()).hexdigest()
        return PrivacyGrant(token=token, kind=kind, title=title, partner=peer)

    for (child, _, _), peer in partners(db, current, lock):
        person = db.get(Person, child)
        owner = person.account_id
        if not db.get(Account, owner).active:
            continue
        target = peer.link.model_dump(mode="json", by_alias=True)
        query = select(ChildWork).where(
            ChildWork.owner == owner,
            ChildWork.reader["publicId"].as_string() == peer.link.public_id,
        )
        for work in db.scalars(query.with_for_update() if lock else query):
            if work.reader != target:
                continue
            source = db.get(PrivateRecord, (owner, "diary", work.record))
            value = note(source, person)
            if value and source.version == work.version:
                yield grant("日记作品", work.record, work.revision, value.title, peer), work, None
        clock = db.get(StudyClock, owner, with_for_update=lock)
        if clock:
            for entry in clock.data["items"]:
                if entry["state"] == "完成" and entry["reader"] == [target]:
                    yield (
                        grant(
                            "专注片段",
                            entry["record"],
                            entry.get("grantRevision", -1),
                            entry["goal"],
                            peer,
                        ),
                        clock,
                        entry,
                    )
    for memory in board(current, db, response).memories:
        if memory.state == "shared":
            yield (
                grant(
                    "年度回忆 · " + memory.kind,
                    memory.key,
                    memory.revision,
                    memory.title,
                    memory.partner,
                ),
                memory,
                None,
            )


@router.get("/child-privacy", operation_id="childPrivacy")
def privacy(current: Current, db: DB, response: Response) -> PrivacyBoard:
    check_device(current, response)
    return PrivacyBoard(grants=[g for g, _, _ in live(db, current, response)])


@router.post("/child-privacy", operation_id="withdrawPrivacy")
def withdraw(body: PrivacyGrant, current: Current, db: DB, response: Response) -> PrivacyBoard:
    lock_self(db, current)
    check_device(current, response)
    conflict = HTTPException(409, "privacy_changed")
    for grant, row, entry in live(db, current, response, True):
        if grant != body:
            continue
        if isinstance(row, ChildWork):
            row.reader = {}
            row.revision += 1
        elif isinstance(row, StudyClock):
            from uuid import UUID

            items = [dict(x, reader=[]) if x is entry else x for x in row.data["items"]]
            row.data = {"items": items, "revision": row.data["revision"] + 1, "last": None}
            selection = db.get(Selection, ("专注", UUID(entry["record"])), with_for_update=True)
            if selection:
                selection.reset()
        else:
            selection = db.get(Selection, (row.kind, row.key), with_for_update=True)
            if not selection or selection.revision != row.revision or selection.state != "shared":
                raise conflict
            selection.reset()
        db.flush()
        result = privacy(current, db, response)
        db.commit()
        return result
    raise conflict
