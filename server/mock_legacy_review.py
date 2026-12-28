"""Offline operator console for fictional local cases only."""

import json
from getpass import getpass
from uuid import UUID

from sqlalchemy import create_engine, select
from sqlalchemy.orm import Session

from yangyang.config import Settings
from yangyang.family.legacy_review import ReviewCase
from yangyang.family.review_desk import FIELDS, ITEM_FIELDS, authorize, decide, inspect_case
from yangyang.main import create_app  # noqa: F401


def main():
    secret = getpass("独立演练凭据：")
    authorize(secret)
    with Session(create_engine(Settings.local().database, hide_parameters=True)) as db:
        for r in db.scalars(select(ReviewCase)):
            print(r.ref, r.category or "legacy", r.history[-1]["state"])
        ref = UUID(input("虚构申请编号："))
        snapshot = inspect_case(db, secret, ref)
        db.rollback()
        print(json.dumps(snapshot, ensure_ascii=False))

        def ask(fields):
            return {key: input(f"{key} 已独立核对通过？输入 y 确认：") == "y" for key in fields}

        checks = ask(FIELDS)
        findings = {}
        for key, condition, authorized, _ in snapshot["items"]:
            print(key, condition, "授权可核对" if authorized else "暂停")
            findings[key] = ask(ITEM_FIELDS)
        if input("只记录模拟复核，不交付。输入 SAVE 保存：") == "SAVE":
            decide(db, secret, ref, snapshot["stamp"], checks, findings)


if __name__ == "__main__":
    main()
