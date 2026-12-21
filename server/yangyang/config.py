import os
from dataclasses import dataclass, field

from sqlalchemy import URL


@dataclass(frozen=True)
class Settings:
    database: URL
    key: bytes = field(repr=False)

    @classmethod
    def local(cls):
        if os.getenv("YY_ENV") not in ("development", "test"):
            raise RuntimeError("请显式配置本地开发或测试环境")
        key = bytes.fromhex(os.environ["YY_IDENTITY_KEY"])
        if len(key) != 32:
            raise RuntimeError("请配置独立的 32 字节身份服务密钥")
        return cls(
            URL.create(
                "postgresql+psycopg",
                username="yangyang",
                password=os.environ["YY_DB_PASSWORD"],
                host="127.0.0.1",
                port=55432,
                database="yangyang",
            ),
            key,
        )
