import unicodedata
from typing import Literal
from uuid import UUID

from pydantic import BaseModel, ConfigDict, Field, field_validator
from pydantic.alias_generators import to_camel


class Model(BaseModel):
    model_config = ConfigDict(alias_generator=to_camel, populate_by_name=True, extra="forbid")


class PhoneRequest(Model):
    # 本地仅接收预留的虚构号码，不收集真实手机号。
    phone: str = Field(pattern=r"^1000000[0-9]{4}$")


class PhoneChallenge(Model):
    challenge_id: UUID
    expires_in: int
    retry_after: int
    development_code: str


class PhoneProof(Model):
    challenge_id: UUID
    code: str = Field(pattern=r"^[0-9]{6}$")


class Nickname(Model):
    nickname: str = Field(max_length=24)

    @field_validator("nickname")
    @classmethod
    def clean(cls, value):
        if any(unicodedata.category(c) in ("Cc", "Cs") for c in value):
            raise ValueError("昵称不能包含控制字符")
        return value.strip()


class VerifyRequest(Nickname, PhoneProof):
    device: Literal["ios", "android"]


class Profile(Model):
    yangyang_id: str
    nickname: str


class SignIn(Model):
    token: str
    profile: Profile
    created: bool


class Problem(Model):
    code: str


class Recovery(Model):
    public_id: str = Field(pattern=r"^YY[0-9]{10}$")
    device: Literal["ios", "android"]
    confirmed: bool


class PhoneRecovery(Recovery):
    challenge_id: UUID
    code: str = Field(pattern=r"^[0-9]{6}$")


class ReviewRecovery(Recovery):
    receipt: str = Field(pattern=r"^[a-f0-9]{24}$")
