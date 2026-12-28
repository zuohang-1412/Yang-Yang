"""Only the author selects a source. Saved links contain no media or transcript."""

import hmac
import json
from datetime import UTC, date, datetime
from hashlib import sha256
from uuid import NAMESPACE_URL, UUID, uuid5

from cryptography.hazmat.primitives.ciphers.aead import AESGCM
from fastapi import HTTPException
from sqlalchemy import select

from yangyang.identity.models import Account, Person
from yangyang.identity.personal_entries import PrivateLetter
from yangyang.identity.records import PrivateRecord

from .child_works import note
from .gift_api import Invitation, checked_entries, unpack
from .models import ArchiveMark
from .oral_history import OralHistory


def sources(db, key, scope, people):
    home, _members, me = scope
    family, actor = home.family_id, me.member_ref
    result = {}
    if actor not in people:
        return result
    cipher = AESGCM(hmac.digest(key, b"oral-history-v1", "sha256"))
    clips = select(OralHistory).filter_by(family=family, speaker=actor, state="saved", museum=True)
    for r in db.scalars(clips.with_for_update(read=True)):
        if (
            not r.payload
            or r.editor not in people
            or str(r.owner) != people[actor][0]
            or str(r.organizer) != people[r.editor][0]
        ):
            continue
        aad = b"".join(v.bytes for v in (family, r.ref, r.speaker, r.editor, r.owner, r.organizer))
        token = hmac.digest(key, b"oral-link:" + aad + str(r.revision).encode(), "sha256").hex()
        data = json.loads(cipher.decrypt(r.payload[:12], r.payload[12:], aad))
        result[token] = {
            "title": "口述史 · " + data["transcript"][:30],
            "day": data["recorded"][:10],
            "story": data["transcript"],
            "credit": f"讲述人 {data['speaker']} · 整理人 {data['editor']}",
            "audio": data["audio"],
            "photo": "",
        }
    owner = UUID(people[actor][0])
    person = db.get(Person, me.person_id)
    account = db.get(Account, owner)

    def add(stamp, title, day, body, *, private_letter=False):
        context = json.dumps([str(family), str(actor), str(owner), stamp]).encode()
        token = hmac.digest(key, b"museum-link:" + context, "sha256").hex()
        result[token] = {
            "title": title,
            "private_letter": private_letter,
            "day": day,
            "story": body,
            "credit": people[actor][1],
            "photo": "",
        }

    opened = select(PrivateLetter).filter_by(owner=owner, state="opened")
    for letter in db.scalars(opened.with_for_update(read=True)):
        if letter.body and letter.opens_ms <= datetime.now(UTC).timestamp() * 1000:
            add(
                [str(letter.letter), letter.version, "letter"],
                f"未来信 · 第{letter.number}封",
                letter.day,
                letter.body,
                private_letter=True,
            )

    marks = {
        mark.story: mark.version
        for mark in db.scalars(
            select(ArchiveMark)
            .filter_by(owner=me.person_id, archived=True)
            .with_for_update(read=True)
        )
    }
    if marks:
        diaries = select(PrivateRecord).filter_by(owner=owner, kind="diary")
        for row in db.scalars(diaries.with_for_update(read=True)):
            story = uuid5(NAMESPACE_URL, f"yangyang/personal/{account.public_id}/{row.record}")
            if story not in marks or row.video or not (work := note(row, person)):
                continue
            fields = json.loads(row.payload)
            try:
                day = date.fromisoformat((fields.get("occurredAt") or fields["time"])[:10])
            except (ValueError, KeyError, TypeError):
                continue
            if day <= date.today():
                add(
                    [str(story), marks[story], row.version],
                    "人生档案库 · " + (work.title or work.body[:20]),
                    day.isoformat(),
                    work.body,
                )

    cipher = AESGCM(hmac.digest(key, b"gift-preview-v1", "sha256"))
    invites = (
        select(Invitation)
        .filter_by(family=family, author=actor)
        .where(Invitation.state.in_(["pending", "later"]))
    )
    for inv in db.scalars(invites.with_for_update(read=True)):
        if not inv.payload or inv.event == "未来信":
            continue
        try:
            items = checked_entries(db, scope, inv)
        except HTTPException:
            continue
        for digest, item in items.items():
            if item.kind != "家书" or len(item.signers) != 1 or item.creator != actor:
                continue
            value = unpack(cipher, inv).get(digest)
            if value and sha256(value.encode()).hexdigest() == digest:
                add(
                    [inv.ref, digest, item.stamp],
                    "成长礼 · 家书 · " + value[:20],
                    item.occurred,
                    value,
                )
    return result
