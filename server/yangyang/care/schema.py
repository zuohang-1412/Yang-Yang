from datetime import datetime, timedelta
from typing import Literal
from uuid import UUID

from pydantic import AwareDatetime, Field, model_validator

from yangyang.identity.schema import Model

Category = Literal["sleep", "food"]
Access = Literal["view", "record"]


class CareRecipient(Model):
    member_ref: UUID
    nickname: str
    yangyang_id: str
    role: str
    invitation_tail: str


class CareOption(Model):
    family_id: UUID
    family_name: str
    roster_version: int
    child_ref: UUID
    child_name: str
    child_number: int
    recipients: list[CareRecipient]


class CareOptions(Model):
    items: list[CareOption]


class CareRequest(Model):
    family_id: UUID
    roster_version: int = Field(ge=1)
    child_ref: UUID
    recipient_ref: UUID
    category: Category
    access: Access
    history_ms: int = Field(default=0, ge=0, le=253402300799999)
    starts_at: AwareDatetime
    ends_at: AwareDatetime
    request_id: UUID

    @model_validator(mode="after")
    def check_period(self):
        if not timedelta(0) < self.ends_at - self.starts_at <= timedelta(days=1):
            raise ValueError("请核对照护时段")
        return self


class CareHousehold(Model):
    family_id: UUID


class CareInvitation(Model):
    relation_id: str = ""
    grant_id: UUID
    direction: Literal["sent", "received"]
    family_name: str
    child_name: str
    sender_name: str
    recipient_name: str
    invitation_tail: str
    role: str
    category: Category
    access: Access
    history_ms: int = Field(default=0, ge=0, le=253402300799999)
    starts_at: datetime
    ends_at: datetime
    status: Literal["pending", "accepted", "declined", "stale", "expired", "revoked"]
    revoked_at: str
    taken_at: str = ""
    claim_until: str = ""


class CareRevocation(Model):
    grant_id: UUID


class CareInvitations(Model):
    items: list[CareInvitation]


class CareDecision(Model):
    grant_id: UUID
    decision: Literal["accept", "decline"]


class CareScope(Model):
    grant_id: UUID
    category: Category


class SampleRequest(CareScope):
    occurred_ms: int = Field(default=0, ge=0, le=253402300799999)
    request_id: UUID


class SampleReceipt(Model):
    occurred_ms: int = 0
    child_name: str
    category: Category
    author_name: str
    recorded_at: datetime


class CareView(Model):
    category: Category
    samples: list[SampleReceipt]


class ManagedChild(Model):
    story_ref: str
    family_id: UUID
    family_name: str
    roster_version: int
    child_ref: UUID
    child_name: str
    child_number: int
    authorization_ref: UUID


class ManagedChildren(Model):
    items: list[ManagedChild]


class FeedScope(Model):
    target: str = Field(max_length=110)


class FeedValues(Model):
    occurred: AwareDatetime
    amount: float = Field(gt=0, le=10000, strict=True)
    unit: Literal["毫升", "克", "分钟"]
    note: str = Field(max_length=300)
    feeder: str = Field(max_length=40)

    @model_validator(mode="after")
    def validate_duration(self):
        if self.unit == "分钟" and (not self.amount.is_integer() or self.amount > 1440):
            raise ValueError("invalid_duration")
        return self


class FeedRequest(FeedScope, FeedValues):
    request_id: UUID
    decision: Literal["check", "keep", "merge"]
    candidate: str = Field(max_length=36)


class FeedEntry(FeedValues):
    id: UUID
    recorded: AwareDatetime
    author: str
    merged_into: str


class FeedHistory(Model):
    items: list[FeedEntry]
    conflict: str


class SleepRequest(FeedScope):
    occurred: AwareDatetime
    request_id: UUID


class WakeRequest(SleepRequest):
    sleep_id: UUID


class NightRequest(WakeRequest):
    resumed: AwareDatetime


class NightNote(Model):
    occurred: AwareDatetime
    resumed: AwareDatetime
    disputed: bool
    author: str


class SleepEntry(Model):
    notes: list[NightNote] = Field(default=[])
    sleep_id: UUID
    occurred: AwareDatetime
    author: str


class FinishedSleep(SleepEntry):
    ended: AwareDatetime
    end_author: str


class SleepState(Model):
    history: list[FinishedSleep]
    items: list[SleepEntry]
    conflict: bool


class BowelRequest(SleepRequest):
    note: str = Field(max_length=200, pattern=r"^[^\x00]*$")


class BowelEntry(Model):
    occurred: AwareDatetime
    author: str
    note: str


class BowelHistory(Model):
    items: list[BowelEntry]


class MedicationKey(FeedScope):
    id: UUID


class MedicationUpload(MedicationKey):
    name: str = Field(min_length=1, max_length=80)
    occurred: AwareDatetime
    confirmed: AwareDatetime


class MedicationFact(Model):
    id: UUID
    mine: bool
    author: str
    name: str
    occurred: AwareDatetime
    confirmed: AwareDatetime
    withdrawn: str


class MedicationHistory(Model):
    items: list[MedicationFact]


class ChecklistKey(Model):
    key: str = Field(max_length=80)


class ChecklistSend(CareRevocation):
    version: int = Field(ge=0)
    selection: list[ChecklistKey] = Field(min_length=1, max_length=100)


class ChecklistItem(ChecklistKey):
    ended: str = ""
    occurred: AwareDatetime
    detail: str
    todo: bool
    selected: bool


class ChecklistResult(Model):
    version: int
    items: list[ChecklistItem]
    sent: bool


class TemporaryRequest(CareRequest):
    public_id: str = Field(min_length=1, max_length=16)


class CareCode(Model):
    code: str = Field(min_length=12, max_length=12)


class TemporaryResult(Model):
    invitation: CareInvitation
    code: str
    expires_at: datetime


class MilkValues(Model):
    occurred: AwareDatetime
    kind: Literal["亲喂", "吸奶", "取用"]
    last_side: Literal["左", "右", ""]
    left_seconds: int = Field(strict=True, ge=0, le=86400)
    right_seconds: int = Field(strict=True, ge=0, le=86400)
    left_ml: int = Field(strict=True, ge=0, le=10000)
    right_ml: int = Field(strict=True, ge=0, le=10000)
    batch: str = Field(max_length=36)
    used: int = Field(strict=True, ge=0, le=20000)

    @model_validator(mode="after")
    def consistent(self):
        seconds = self.left_seconds + self.right_seconds
        volume = self.left_ml + self.right_ml
        if self.kind == "取用":
            if not self.batch or not self.used or seconds or volume or self.last_side:
                raise ValueError("invalid withdrawal")
        elif (
            self.batch
            or self.used
            or not self.last_side
            or not 0 < seconds <= 86400
            or (self.kind == "亲喂" and volume)
        ):
            raise ValueError("invalid timer")
        return self


class MilkRequest(MilkValues, FeedScope):
    request_id: UUID


class MilkEntry(MilkValues):
    id: UUID
    recorded: AwareDatetime
    author: str
    remaining: int


class MilkHistory(Model):
    items: list[MilkEntry]
