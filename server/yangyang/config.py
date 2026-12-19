import os
from dataclasses import dataclass, field

from sqlalchemy import URL


@dataclass(frozen=True)
class Settings:
    database: URL
    key: bytes = field(repr=False)

    @classmethod
    def local(cls):
        # 当前只有模拟通道。缺少显式本地配置时拒绝启动。
        if os.getenv("YY_ENV") not in ("development", "test") or os.getenv("YY_SMS") != "mock":
            raise RuntimeError("模拟短信仅可在显式配置的开发或测试环境运行")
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
