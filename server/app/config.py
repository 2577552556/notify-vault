from __future__ import annotations

import os
from pathlib import Path
from zoneinfo import ZoneInfo

BASE_DIR = Path(os.environ.get("VAULT_BASE_DIR", str(Path(__file__).resolve().parent.parent)))
ENV_PATH = BASE_DIR / ".env"


def _load_dotenv(path: Path) -> None:
    if not path.exists():
        return
    for raw_line in path.read_text(encoding="utf-8").splitlines():
        line = raw_line.strip()
        if not line or line.startswith("#") or "=" not in line:
            continue
        k, v = line.split("=", 1)
        k = k.strip()
        v = v.strip().strip("\"").strip("'")
        os.environ.setdefault(k, v)


_load_dotenv(ENV_PATH)

DEEPSEEK_API_KEY = os.environ.get("DEEPSEEK_API_KEY", "").strip()
DEEPSEEK_BASE_URL = os.environ.get("DEEPSEEK_BASE_URL", "https://api.deepseek.com/v1").rstrip("/")
DEEPSEEK_MODEL = os.environ.get("DEEPSEEK_MODEL", "deepseek-flash").strip()
VAULT_TOKEN = os.environ.get("VAULT_TOKEN", "").strip()
HOST = os.environ.get("HOST", "0.0.0.0").strip()
PORT = int(os.environ.get("PORT", "443"))
TZ_NAME = os.environ.get("TZ", "Asia/Shanghai").strip()
LOCAL_TZ = ZoneInfo(TZ_NAME)

DATA_DIR = BASE_DIR / "data"
RAW_DIR = DATA_DIR / "raw"
EXTRACTED_DIR = DATA_DIR / "extracted"
DAILY_DIR = EXTRACTED_DIR / "daily"
CATEGORY_DIR = EXTRACTED_DIR / "categories"
ITEMS_DIR = EXTRACTED_DIR / "items"
DB_PATH = DATA_DIR / "vault.db"

for _d in (DATA_DIR, RAW_DIR, EXTRACTED_DIR, DAILY_DIR, CATEGORY_DIR, ITEMS_DIR):
    _d.mkdir(parents=True, exist_ok=True)
