"""Public directory only. Never accept personal text or a caller-supplied URL."""

import logging
import os
from typing import Literal

from fastapi import APIRouter
from pydantic import BaseModel, ConfigDict

from .identity.schema import Problem

router = APIRouter(responses={422: {"model": Problem}})
EDITION = "US-20261226-1"


class KnowledgeIndex(BaseModel):
    edition: str
    source: str
    status: str


class IndexReport(BaseModel):
    model_config = ConfigDict(extra="forbid")
    edition: Literal["US-20261226-1"]
    reason: Literal["链接失效", "范围有误", "公告已变更"]


@router.get("/v1/knowledge", operation_id="knowledgeIndex")
def knowledge_index() -> KnowledgeIndex:
    return KnowledgeIndex(
        edition=EDITION,
        source="https://www.fda.gov/drugs/drug-safety-and-availability/drug-recalls",
        status="active",
    )


@router.post("/v1/knowledge/report", operation_id="reportIndex", status_code=204)
def report_index(body: IndexReport):
    logging.getLogger(__name__).warning("知识目录纠错 %s %s", body.edition, body.reason)


class ParentingIndex(BaseModel):
    edition: str
    stages: str


class ParentingReport(BaseModel):
    model_config = ConfigDict(extra="forbid")
    edition: Literal["CDC-20240515-1"]
    stage: Literal["新生儿", "婴儿", "幼儿", "学龄前"]
    reason: Literal["时长存疑", "链接失效", "范围有误"]


@router.get("/v1/knowledge/parenting", operation_id="parentingIndex")
def parenting_index() -> ParentingIndex:
    removed = os.getenv("YY_WITHDRAW_PARENTING", "").split(",")
    return ParentingIndex(
        edition="CDC-20240515-1",
        stages=",".join(s for s in ("新生儿", "婴儿", "幼儿", "学龄前") if s not in removed),
    )


@router.post("/v1/knowledge/parenting", operation_id="reportParenting", status_code=204)
def report_parenting(body: ParentingReport):
    logging.getLogger(__name__).warning("育儿纠错 %s %s %s", body.edition, body.stage, body.reason)
