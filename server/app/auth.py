from __future__ import annotations

import base64
import hashlib
import hmac
import json
import os
import secrets
import threading
import time
from pathlib import Path
from typing import Any

from .config import DATA_DIR

AUTH_FILE = DATA_DIR / "auth.json"
DEFAULT_USERNAME = os.environ.get("VAULT_DEFAULT_USER", "admin").strip() or "admin"
DEFAULT_PASSWORD = os.environ.get("VAULT_DEFAULT_PASSWORD", "changeme")

SCRYPT_N = 2**15
SCRYPT_R = 8
SCRYPT_P = 1
SCRYPT_DKLEN = 32
SESSION_TTL_SECONDS = 60 * 60 * 24 * 7  # 7 days

_AUTH_LOCK = threading.Lock()
_FAILED_LOGINS: dict[str, list[float]] = {}
MAX_FAILED_PER_MIN = 10


def hash_password(password: str) -> str:
    salt = secrets.token_bytes(16)
    dk = hashlib.scrypt(
        password.encode("utf-8"),
        salt=salt,
        n=SCRYPT_N,
        r=SCRYPT_R,
        p=SCRYPT_P,
        maxmem=64 * 1024 * 1024,
        dklen=SCRYPT_DKLEN,
    )
    return f"scrypt${SCRYPT_N}${SCRYPT_R}${SCRYPT_P}${salt.hex()}${dk.hex()}"


def verify_password(password: str, stored_hash: str) -> bool:
    try:
        parts = stored_hash.split("$")
        if len(parts) != 6 or parts[0] != "scrypt":
            return False
        n, r, p = int(parts[1]), int(parts[2]), int(parts[3])
        salt = bytes.fromhex(parts[4])
        expected = bytes.fromhex(parts[5])
        dk = hashlib.scrypt(
            password.encode("utf-8"),
            salt=salt,
            n=n,
            r=r,
            p=p,
            maxmem=64 * 1024 * 1024,
            dklen=len(expected),
        )
        return hmac.compare_digest(dk, expected)
    except Exception:
        return False


def _write_auth_file(data: dict[str, Any]) -> None:
    tmp = AUTH_FILE.with_suffix(".tmp")
    tmp.write_text(json.dumps(data, ensure_ascii=False, indent=2), encoding="utf-8")
    os.chmod(tmp, 0o600)
    tmp.replace(AUTH_FILE)
    os.chmod(AUTH_FILE, 0o600)


def init_auth() -> dict[str, Any]:
    with _AUTH_LOCK:
        if AUTH_FILE.exists():
            return json.loads(AUTH_FILE.read_text(encoding="utf-8"))
        data = {
            "username": DEFAULT_USERNAME,
            "password_hash": hash_password(DEFAULT_PASSWORD),
            "session_secret": secrets.token_hex(32),
            "password_version": 1,
            "updated_at": int(time.time()),
        }
        _write_auth_file(data)
        return data


def _load_auth() -> dict[str, Any]:
    if not AUTH_FILE.exists():
        return init_auth()
    return json.loads(AUTH_FILE.read_text(encoding="utf-8"))


def check_rate_limit(client_ip: str) -> bool:
    now = time.time()
    recent = [t for t in _FAILED_LOGINS.get(client_ip, []) if now - t < 60.0]
    _FAILED_LOGINS[client_ip] = recent
    return len(recent) < MAX_FAILED_PER_MIN


def record_login_failure(client_ip: str) -> None:
    now = time.time()
    recent = [t for t in _FAILED_LOGINS.get(client_ip, []) if now - t < 60.0]
    recent.append(now)
    _FAILED_LOGINS[client_ip] = recent


def clear_login_failures(client_ip: str) -> None:
    _FAILED_LOGINS.pop(client_ip, None)


def authenticate(username: str, password: str) -> tuple[bool, str]:
    data = _load_auth()
    if not hmac.compare_digest(username.strip(), str(data["username"])):
        return False, ""
    if not verify_password(password, str(data["password_hash"])):
        return False, ""
    token = issue_session_token(data)
    return True, token


def issue_session_token(data: dict[str, Any] | None = None) -> str:
    if data is None:
        data = _load_auth()
    payload = {
        "u": data["username"],
        "v": int(data.get("password_version", 1)),
        "exp": int(time.time()) + SESSION_TTL_SECONDS,
    }
    raw = base64.urlsafe_b64encode(
        json.dumps(payload, separators=(",", ":")).encode("utf-8")
    ).decode("ascii")
    sig = hmac.new(
        bytes.fromhex(data["session_secret"]),
        raw.encode("ascii"),
        hashlib.sha256,
    ).hexdigest()
    return f"{raw}.{sig}"


def verify_session_token(token: str) -> str | None:
    if not token or "." not in token:
        return None
    try:
        raw, sig = token.rsplit(".", 1)
        data = _load_auth()
        expected = hmac.new(
            bytes.fromhex(data["session_secret"]),
            raw.encode("ascii"),
            hashlib.sha256,
        ).hexdigest()
        if not hmac.compare_digest(sig, expected):
            return None
        payload = json.loads(base64.urlsafe_b64decode(raw.encode("ascii")).decode("utf-8"))
        if int(payload.get("exp", 0)) < int(time.time()):
            return None
        if int(payload.get("v", -1)) != int(data.get("password_version", 1)):
            return None
        if not hmac.compare_digest(str(payload.get("u", "")), str(data["username"])):
            return None
        return str(data["username"])
    except Exception:
        return None


def change_password(current_password: str, new_password: str) -> tuple[bool, str, str]:
    if not new_password:
        return False, "新密码不能为空", ""
    if len(new_password) > 128:
        return False, "密码长度不能超过 128 位", ""
    with _AUTH_LOCK:
        data = _load_auth()
        if not verify_password(current_password, str(data["password_hash"])):
            return False, "当前密码不正确", ""
        # 允许新旧密码相同，但始终用全新随机盐重新计算不可逆 scrypt 哈希
        data["password_hash"] = hash_password(new_password)
        data["password_version"] = int(data.get("password_version", 1)) + 1
        data["updated_at"] = int(time.time())
        _write_auth_file(data)
        new_session = issue_session_token(data)
        return True, "密码修改成功", new_session
