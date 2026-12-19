"""仅首次运行时生成本地模拟环境。保留既有密钥。"""

import os
import secrets
from pathlib import Path

path = Path(__file__).with_name(".env")
with open(path, "x", opener=lambda name, flags: os.open(name, flags, 0o600)) as file:
    file.write("YY_ENV=development\nYY_SMS=mock\n")
    file.write(f"YY_DB_PASSWORD={secrets.token_hex(24)}\n")
    file.write(f"YY_IDENTITY_KEY={secrets.token_hex(32)}\n")
