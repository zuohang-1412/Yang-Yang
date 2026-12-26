"""Public directory only. Never accept personal text or a caller-supplied URL."""

import logging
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
