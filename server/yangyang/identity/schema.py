import unicodedata
from typing import Annotated, Literal

from pydantic import AfterValidator, BaseModel, ConfigDict, Field, field_validator
from pydantic.alias_generators import to_camel


class Model(BaseModel):
    model_config = ConfigDict(alias_generator=to_camel, populate_by_name=True, extra="forbid")


Phone = Annotated[str, Field(pattern=r"^1[3-9][0-9]{9}$")]


def validate_password(value: str) -> str:
    if len(value.strip()) < 10:
        raise ValueError("密码至少 10 位")
    return value


Password = Annotated[
    str, Field(min_length=10, max_length=128, repr=False), AfterValidator(validate_password)
]


class PasswordProof(Model):
    password: Password


class PasswordChange(PasswordProof):
    new_password: Password


class PhonePassword(PasswordProof):
    phone: Phone


class PasswordLogin(PhonePassword):
    device: Literal["ios", "android"]


class Nickname(Model):
    nickname: str = Field(max_length=24)

    @field_validator("nickname")
    @classmethod
    def clean(cls, value):
        if any(unicodedata.category(c) in ("Cc", "Cs") for c in value):
            raise ValueError("昵称不能包含控制字符")
        return value.strip()


class Registration(Nickname, PasswordLogin):
    pass


class Profile(Model):
    yangyang_id: str
    nickname: str


class SignIn(Model):
    token: str
    profile: Profile
    created: bool


class Problem(Model):
    code: str
