"""给本地虚构复核申请添加一步模拟处理。只推进状态，不替任何人表态或授予权限。"""

from argparse import ArgumentParser
from uuid import UUID

from sqlalchemy import create_engine, func, select
from sqlalchemy.orm import Session

from yangyang.children.models import ChildReviewCase, ChildReviewEvent
from yangyang.config import Settings


def advance(engine, ref: UUID, version: int, outcome: str):
    with Session(engine) as db, db.begin():
        case = db.get(ChildReviewCase, ref, with_for_update=True)
        e = ChildReviewEvent
        last = db.scalar(select(e).where(e.case_id == ref).order_by(e.version.desc()).limit(1))
        allowed = {
            "submitted": ("needs_info", "returned", "closed"),
            "supplemented": ("returned", "closed"),
            "returned": ("closed",),
            "appealed": ("closed",),
        }
        if (
            not case
            or not last
            or last.version != version
            or outcome not in allowed.get(last.status, ())
        ):
            raise ValueError("请核对模拟申请、当前步骤与版本。")
        if outcome == "closed":
            case.closed_at = func.clock_timestamp()
        db.add(e(case_id=ref, version=version + 1, status=outcome))


if __name__ == "__main__":
    parser = ArgumentParser(description=__doc__)
    parser.add_argument("case", type=UUID)
    parser.add_argument("version", type=int)
    parser.add_argument("outcome", choices=["needs_info", "returned", "closed"])
    args = parser.parse_args()
    engine = create_engine(Settings.local().database, hide_parameters=True)
    try:
        advance(engine, args.case, args.version, args.outcome)
        print("已添加模拟复核步骤，原代管变更未生效。")
    finally:
        engine.dispose()
