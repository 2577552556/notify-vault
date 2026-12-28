from __future__ import annotations

import hashlib
import json
import math
import re
import sqlite3
import threading
import uuid
from datetime import datetime, timedelta
from pathlib import Path
from typing import Any

from .config import CATEGORY_DIR, DAILY_DIR, DB_PATH, ITEMS_DIR, LOCAL_TZ, RAW_DIR

_WRITE_LOCK = threading.Lock()
_FTS_MODE = "none"  # "trigram" | "unicode61" | "none"

DOMAIN_LABELS = {
    "life": "生活日常",
    "dev": "AI / 开发",
    "noise": "噪音拦截",
}

INTENT_LABELS = {
    "act_now": "需立即处理",
    "fyi": "知悉归档",
    "ignore": "静默噪音",
}

NOTICE_TYPE_LABELS = {
    "pickup": "取件码",
    "parcel": "快递",
    "meeting": "会议",
    "travel": "出行",
    "bill": "账单",
    "chat": "消息",
    "otp": "验证码",
    "ad": "广告",
    "dev_decision": "开发决策",
    "dev_progress": "开发进度",
    "system": "系统通知",
    "memo": "备忘",
}

_CAT_TO_DEFAULT_NOTICE_TYPE = {
    "pickup": "pickup",
    "delivery": "parcel",
    "order": "parcel",
    "finance": "bill",
    "schedule": "meeting",
    "social": "chat",
    "dev_blocked": "dev_decision",
    "dev_done": "dev_progress",
    "dev_doc": "memo",
    "memo": "memo",
    "note": "memo",
    "noise": "ad",
    "verification_or_ad": "ad",
}

CATEGORY_LABELS = {
    # Life domain
    "pickup": "取件 / 取餐码",
    "delivery": "快递 / 订单",
    "finance": "账单 / 财务",
    "schedule": "日程 / 出行",
    "social": "重要人际消息",
    "memo": "个人备忘 / 资料",
    # Dev / AI Agent domain
    "dev_blocked": "AI 等你决策",
    "dev_done": "开发进度 / 已完成",
    "dev_doc": "方案 / 审计 / 学习",
    # Noise
    "noise": "验证码 / 广告噪音",
    # Legacy compatibility labels
    "todo": "待办事项",
    "order": "快递与订单",
    "note": "备忘与笔记",
    "contact": "联系人与信息",
    "verification_or_ad": "验证码/广告噪音",
    "other": "其他记录",
}

SOURCE_LABELS = {
    "message": "信息/短信",
    "notification": "iPhone 通知",
    "mac_notification": "Mac 通知",
    "chat_digest": "每日聊天汇总",
    "email": "邮件",
    "note": "备忘录",
    "screenshot": "截图/图片",
    "clipboard": "剪贴板",
    "other": "其他",
}


_CONTAINER_APP_NAMES = {
    "微信",
    "wechat",
    "信息",
    "短信",
    "imessage",
    "sms",
    "邮件",
    "mail",
    "钉钉",
    "飞书",
    "企业微信",
    "qq",
    "telegram",
    "slack",
    "antigravity",
    "orca",
    "cursor",
    "claude",
    "codex",
    "vs code",
    "vscode",
    "windsurf",
    "xcode",
    "github",
    "gitlab",
    "通知",
    "iphone 通知",
    "mac 通知",
    "其他项目",
    "其他",
}

_MESSAGING_APPS = {"微信", "wechat", "信息", "短信", "imessage", "sms", "邮件", "mail", "钉钉", "飞书", "企业微信", "qq", "telegram", "slack"}


def compute_group_key(app_name: str, project_name: str, sender: str, source: str) -> str:
    app = (app_name or "").strip()
    proj = (project_name or "").strip()
    snd = (sender or "").strip()
    if proj:
        return f"{app} · {proj}" if app else proj
    # Messaging apps should group by the actual person or chat group, not lump everyone into "微信"/"信息"
    if app.lower() in _MESSAGING_APPS and snd:
        return snd
    if app:
        return app
    if snd:
        return snd
    return SOURCE_LABELS.get(source, source) or "其他项目"


def _get_conn() -> sqlite3.Connection:
    conn = sqlite3.connect(str(DB_PATH), timeout=30.0)
    conn.row_factory = sqlite3.Row
    conn.execute("PRAGMA journal_mode=WAL;")
    return conn


def _fts_text_for_row(row_dict: dict[str, Any]) -> str:
    parts = [
        row_dict.get("title", ""),
        row_dict.get("summary", ""),
        row_dict.get("raw_content", ""),
        row_dict.get("app_name", ""),
        row_dict.get("project_name", ""),
        row_dict.get("sender", ""),
        row_dict.get("group_key", ""),
        " ".join(row_dict.get("key_points") or []),
        " ".join(row_dict.get("action_items") or []),
        " ".join(row_dict.get("tags") or []),
    ]
    ent = row_dict.get("entities") or {}
    for vals in ent.values():
        if isinstance(vals, list):
            parts.append(" ".join(str(v) for v in vals))
    return "\n".join(p for p in parts if p)


def _sync_fts_row(conn: sqlite3.Connection, item_dict: dict[str, Any]) -> None:
    if _FTS_MODE == "none":
        return
    try:
        conn.execute("DELETE FROM items_fts WHERE item_id = ?", (item_dict["id"],))
        conn.execute(
            "INSERT INTO items_fts (item_id, search_text) VALUES (?, ?)",
            (item_dict["id"], _fts_text_for_row(item_dict)),
        )
    except Exception:
        pass


def _delete_fts_row(conn: sqlite3.Connection, item_id: str) -> None:
    if _FTS_MODE == "none":
        return
    try:
        conn.execute("DELETE FROM items_fts WHERE item_id = ?", (item_id,))
    except Exception:
        pass


def init_db() -> None:
    global _FTS_MODE
    with _WRITE_LOCK:
        conn = _get_conn()
        try:
            conn.execute(
                """
                CREATE TABLE IF NOT EXISTS items (
                    id TEXT PRIMARY KEY,
                    content_hash TEXT UNIQUE NOT NULL,
                    source TEXT NOT NULL,
                    app_name TEXT DEFAULT "",
                    project_name TEXT DEFAULT "",
                    group_key TEXT DEFAULT "",
                    sender TEXT DEFAULT "",
                    input_title TEXT DEFAULT "",
                    raw_content TEXT DEFAULT "",
                    received_at TEXT DEFAULT "",
                    created_at TEXT NOT NULL,
                    day_key TEXT NOT NULL,
                    title TEXT NOT NULL,
                    summary TEXT NOT NULL,
                    domain TEXT NOT NULL DEFAULT 'life',
                    category TEXT NOT NULL,
                    notice_type TEXT NOT NULL DEFAULT '',
                    intent TEXT NOT NULL DEFAULT 'fyi',
                    importance TEXT NOT NULL,
                    is_noise INTEGER NOT NULL DEFAULT 0,
                    is_read INTEGER NOT NULL DEFAULT 0,
                    is_handled INTEGER NOT NULL DEFAULT 0,
                    status TEXT NOT NULL DEFAULT 'ready',
                    error_message TEXT DEFAULT "",
                    key_points_json TEXT NOT NULL,
                    action_items_json TEXT NOT NULL,
                    completed_actions_json TEXT NOT NULL DEFAULT '[]',
                    entities_json TEXT NOT NULL,
                    tags_json TEXT NOT NULL,
                    raw_path TEXT DEFAULT "",
                    image_path TEXT DEFAULT "",
                    md_path TEXT DEFAULT "",
                    model TEXT DEFAULT "",
                    tokens_used INTEGER DEFAULT 0
                );
                """
            )
            conn.execute(
                """
                CREATE TABLE IF NOT EXISTS chat_messages (
                    id TEXT PRIMARY KEY,
                    group_key TEXT NOT NULL,
                    role TEXT NOT NULL,
                    content TEXT NOT NULL,
                    created_at TEXT NOT NULL,
                    tokens_used INTEGER DEFAULT 0
                );
                """
            )
            conn.execute(
                """
                CREATE TABLE IF NOT EXISTS kv_settings (
                    key TEXT PRIMARY KEY,
                    value TEXT NOT NULL,
                    updated_at TEXT NOT NULL
                );
                """
            )
            conn.execute(
                """
                CREATE TABLE IF NOT EXISTS entities (
                    id TEXT PRIMARY KEY,
                    canonical_name TEXT UNIQUE NOT NULL,
                    entity_type TEXT NOT NULL DEFAULT 'person',
                    aliases_json TEXT NOT NULL DEFAULT '[]',
                    domain TEXT NOT NULL DEFAULT 'life',
                    mention_count INTEGER NOT NULL DEFAULT 1,
                    first_seen_at TEXT NOT NULL,
                    last_seen_at TEXT NOT NULL,
                    ttl_days REAL NOT NULL DEFAULT 14.0,
                    expires_at TEXT NOT NULL,
                    pinned INTEGER NOT NULL DEFAULT 0
                );
                """
            )
            conn.execute("CREATE INDEX IF NOT EXISTS idx_entities_expires ON entities(expires_at ASC);")
            conn.execute("CREATE INDEX IF NOT EXISTS idx_entities_last_seen ON entities(last_seen_at DESC);")
            conn.execute("CREATE INDEX IF NOT EXISTS idx_items_created ON items(created_at DESC);")
            conn.execute("CREATE INDEX IF NOT EXISTS idx_items_day ON items(day_key);")
            conn.execute("CREATE INDEX IF NOT EXISTS idx_items_category ON items(category);")
            conn.execute("CREATE INDEX IF NOT EXISTS idx_items_noise ON items(is_noise);")
            conn.execute("CREATE INDEX IF NOT EXISTS idx_chat_group_created ON chat_messages(group_key, created_at ASC);")

            cols = {r[1] for r in conn.execute("PRAGMA table_info(items)").fetchall()}
            if "app_name" not in cols:
                conn.execute("ALTER TABLE items ADD COLUMN app_name TEXT DEFAULT ''")
            if "project_name" not in cols:
                conn.execute("ALTER TABLE items ADD COLUMN project_name TEXT DEFAULT ''")
            if "group_key" not in cols:
                conn.execute("ALTER TABLE items ADD COLUMN group_key TEXT DEFAULT ''")
            if "is_read" not in cols:
                conn.execute("ALTER TABLE items ADD COLUMN is_read INTEGER NOT NULL DEFAULT 0")
            if "is_handled" not in cols:
                conn.execute("ALTER TABLE items ADD COLUMN is_handled INTEGER NOT NULL DEFAULT 0")
            if "status" not in cols:
                conn.execute("ALTER TABLE items ADD COLUMN status TEXT NOT NULL DEFAULT 'ready'")
            if "error_message" not in cols:
                conn.execute("ALTER TABLE items ADD COLUMN error_message TEXT DEFAULT ''")
            if "completed_actions_json" not in cols:
                conn.execute("ALTER TABLE items ADD COLUMN completed_actions_json TEXT NOT NULL DEFAULT '[]'")
            if "domain" not in cols:
                conn.execute("ALTER TABLE items ADD COLUMN domain TEXT NOT NULL DEFAULT 'life'")
            if "intent" not in cols:
                conn.execute("ALTER TABLE items ADD COLUMN intent TEXT NOT NULL DEFAULT 'fyi'")
            if "notice_type" not in cols:
                conn.execute("ALTER TABLE items ADD COLUMN notice_type TEXT NOT NULL DEFAULT ''")

            conn.execute("CREATE INDEX IF NOT EXISTS idx_items_group_key ON items(group_key);")
            conn.execute("CREATE INDEX IF NOT EXISTS idx_items_status ON items(status);")
            conn.execute("CREATE INDEX IF NOT EXISTS idx_items_domain ON items(domain);")
            conn.execute("CREATE INDEX IF NOT EXISTS idx_items_intent ON items(intent);")
            conn.execute("CREATE INDEX IF NOT EXISTS idx_items_notice_type ON items(notice_type);")

            # Backfill group_key for any legacy rows
            legacy_rows = conn.execute(
                "SELECT id, app_name, project_name, sender, source FROM items WHERE group_key IS NULL OR group_key = ''"
            ).fetchall()
            for r in legacy_rows:
                gk = compute_group_key(r["app_name"], r["project_name"], r["sender"], r["source"])
                conn.execute("UPDATE items SET group_key = ? WHERE id = ?", (gk, r["id"]))

            # Initialize FTS5 search index (prefer trigram for CJK substring support)
            _FTS_MODE = "none"
            fts_exists = conn.execute(
                "SELECT sql FROM sqlite_master WHERE type='table' AND name='items_fts'"
            ).fetchone()
            if fts_exists:
                sql_def = (fts_exists["sql"] or "").lower()
                _FTS_MODE = "trigram" if "trigram" in sql_def else "unicode61"
            else:
                for mode, tok in [("trigram", "trigram"), ("unicode61", "unicode61")]:
                    try:
                        conn.execute(
                            f"CREATE VIRTUAL TABLE items_fts USING fts5(item_id UNINDEXED, search_text, tokenize='{tok}')"
                        )
                        _FTS_MODE = mode
                        break
                    except Exception:
                        continue

            if _FTS_MODE != "none":
                fts_cnt = conn.execute("SELECT COUNT(*) FROM items_fts").fetchone()[0]
                item_cnt = conn.execute("SELECT COUNT(*) FROM items").fetchone()[0]
                if fts_cnt != item_cnt:
                    conn.execute("DELETE FROM items_fts")
                    for r in conn.execute("SELECT * FROM items").fetchall():
                        _sync_fts_row(conn, _row_to_dict(r))

            conn.commit()
        finally:
            conn.close()


def compute_content_hash(
    *,
    source: str,
    app_name: str = "",
    project_name: str = "",
    sender: str = "",
    input_title: str,
    content: str,
    image_bytes: bytes | None = None,
) -> str:
    h = hashlib.sha256()
    norm_text = " ".join((content or "").split()).strip()
    h.update((source or "other").strip().lower().encode("utf-8"))
    h.update(b"\x00")
    h.update((sender or "").strip().encode("utf-8"))
    h.update(b"\x00")
    h.update((input_title or "").strip().encode("utf-8"))
    h.update(b"\x00")
    h.update(norm_text.encode("utf-8"))
    if image_bytes:
        h.update(b"\x00")
        h.update(hashlib.sha256(image_bytes).digest())
    return h.hexdigest()


def _row_to_dict(row: sqlite3.Row) -> dict[str, Any]:
    keys = set(row.keys())
    app_name = row["app_name"] if "app_name" in keys else ""
    project_name = row["project_name"] if "project_name" in keys else ""
    sender = row["sender"]
    source = row["source"]
    group_key = (row["group_key"] if "group_key" in keys else "") or compute_group_key(
        app_name, project_name, sender, source
    )
    image_path = row["image_path"] or ""
    has_image = bool(image_path and Path(image_path).exists())
    domain = (row["domain"] if "domain" in keys and row["domain"] else "life")
    intent = (row["intent"] if "intent" in keys and row["intent"] else "fyi")
    notice_type = (row["notice_type"] if "notice_type" in keys and row["notice_type"] else "") or _CAT_TO_DEFAULT_NOTICE_TYPE.get(row["category"], "system")
    return {
        "id": row["id"],
        "source": source,
        "source_label": SOURCE_LABELS.get(source, source),
        "app_name": app_name,
        "project_name": project_name,
        "group_key": group_key,
        "sender": sender,
        "input_title": row["input_title"],
        "raw_content": row["raw_content"],
        "received_at": row["received_at"],
        "created_at": row["created_at"],
        "day_key": row["day_key"],
        "title": row["title"],
        "summary": row["summary"],
        "domain": domain,
        "domain_label": DOMAIN_LABELS.get(domain, domain),
        "category": row["category"],
        "category_label": CATEGORY_LABELS.get(row["category"], row["category"]),
        "notice_type": notice_type,
        "notice_type_label": NOTICE_TYPE_LABELS.get(notice_type, notice_type),
        "intent": intent,
        "intent_label": INTENT_LABELS.get(intent, intent),
        "importance": row["importance"],
        "is_noise": bool(row["is_noise"]),
        "is_read": bool(row["is_read"]) if "is_read" in keys else False,
        "is_handled": bool(row["is_handled"]) if "is_handled" in keys else False,
        "status": (row["status"] if "status" in keys and row["status"] else "ready"),
        "error_message": (row["error_message"] if "error_message" in keys else "") or "",
        "key_points": json.loads(row["key_points_json"] or "[]"),
        "action_items": json.loads(row["action_items_json"] or "[]"),
        "completed_actions": json.loads(row["completed_actions_json"] or "[]")
        if "completed_actions_json" in keys
        else [],
        "entities": json.loads(row["entities_json"] or "{}"),
        "tags": json.loads(row["tags_json"] or "[]"),
        "raw_path": row["raw_path"],
        "image_path": image_path,
        "has_image": has_image,
        "image_url": f"/api/items/{row['id']}/image" if has_image else "",
        "md_path": row["md_path"],
        "model": row["model"],
        "tokens_used": row["tokens_used"],
    }


def _normalize_dedup_text(text: str) -> str:
    s = (text or "").strip().lower()
    # Remove whitespace and common punctuation so iPhone/Mac formatting differences match
    s = re.sub(r"[\s\u3000\[\]【】()（）<>《》\"'“”‘’,，.。:：;；!！?？·•\-—_]+", "", s)
    return s


def find_recent_duplicate(
    *,
    content: str,
    input_title: str = "",
    within_minutes: int = 20,
) -> dict[str, Any] | None:
    """Cross-device deduplication: catch identical or near-identical notifications
    forwarded across iPhone and Mac within a short window regardless of `source`."""
    norm_new = _normalize_dedup_text(content)
    if len(norm_new) < 6:
        norm_new = _normalize_dedup_text(f"{input_title} {content}")
    if len(norm_new) < 6:
        return None
    cutoff = (datetime.now(LOCAL_TZ) - timedelta(minutes=within_minutes)).strftime("%Y-%m-%d %H:%M:%S")
    conn = _get_conn()
    try:
        rows = conn.execute(
            "SELECT * FROM items WHERE created_at >= ? ORDER BY created_at DESC LIMIT 60",
            (cutoff,),
        ).fetchall()
        for r in rows:
            norm_old = _normalize_dedup_text(r["raw_content"] or "")
            if not norm_old:
                continue
            if norm_new == norm_old:
                return _row_to_dict(r)
            # Substring match for long enough messages (e.g. Mac adds/drops bank prefix)
            shorter, longer = (norm_new, norm_old) if len(norm_new) <= len(norm_old) else (norm_old, norm_new)
            if len(shorter) >= 14 and shorter in longer and (len(shorter) / max(len(longer), 1)) >= 0.72:
                return _row_to_dict(r)
        return None
    finally:
        conn.close()


def find_by_hash(content_hash: str) -> dict[str, Any] | None:
    conn = _get_conn()
    try:
        row = conn.execute("SELECT * FROM items WHERE content_hash = ?", (content_hash,)).fetchone()
        return _row_to_dict(row) if row else None
    finally:
        conn.close()


def _format_item_markdown(item: dict[str, Any]) -> str:
    tags_yaml = ", ".join(json.dumps(t, ensure_ascii=False) for t in item["tags"])
    completed_set = set(item.get("completed_actions") or [])
    lines = [
        "---",
        f"id: {item['id']}",
        f"title: {json.dumps(item['title'], ensure_ascii=False)}",
        f"source: {item['source']}",
        f"sender: {json.dumps(item['sender'], ensure_ascii=False)}",
        f"category: {item['category']}",
        f"importance: {item['importance']}",
        f"created_at: {item['created_at']}",
        f"received_at: {json.dumps(item['received_at'], ensure_ascii=False)}",
        f"tags: [{tags_yaml}]",
        "---",
        "",
        f"# {item['title']}",
        "",
        f"> **摘要**：{item['summary']}",
        "",
        f"- **来源渠道**：{item['source_label']}"
        + (f" ｜ **来源软件**：{item['app_name']}" if item.get("app_name") else "")
        + (f" ｜ **发件人**：{item['sender']}" if item.get("sender") else ""),
        f"- **分类**：{item['category_label']} ｜ **重要度**：{item['importance']}",
        f"- **记录时间**：{item['created_at']}"
        + (f" ｜ **原始时间**：{item['received_at']}" if item["received_at"] else ""),
        "",
    ]
    if item["key_points"]:
        lines.append("## 关键要点")
        for kp in item["key_points"]:
            lines.append(f"- {kp}")
        lines.append("")
    if item["action_items"]:
        lines.append("## 待办跟进")
        for act in item["action_items"]:
            mark = "x" if act in completed_set else " "
            lines.append(f"- [{mark}] {act}")
        lines.append("")

    ent = item.get("entities") or {}
    ent_labels = [
        ("dates", "时间"),
        ("amounts", "金额"),
        ("people", "人物/机构"),
        ("locations", "地点"),
        ("codes", "单号/编码"),
        ("links", "链接"),
    ]
    ent_lines = []
    for k, label in ent_labels:
        vals = ent.get(k) or []
        if vals:
            joined = "、".join(vals)
            ent_lines.append(f"- **{label}**：{joined}")
    if ent_lines:
        lines.append("## 提取实体")
        lines.extend(ent_lines)
        lines.append("")

    if item["raw_content"]:
        lines.extend(
            [
                "<details>",
                "<summary>查看原始文本</summary>",
                "",
                "```text",
                item["raw_content"],
                "```",
                "</details>",
                "",
            ]
        )
    return "\n".join(lines)


def _format_digest_entry(item: dict[str, Any]) -> str:
    time_part = item["created_at"][11:16] if len(item["created_at"]) >= 16 else item["created_at"]
    completed_set = set(item.get("completed_actions") or [])
    header = f"### [{time_part}] {item['title']}（{item['category_label']} / {item['importance']}）"
    meta_parts = [f"渠道：{item['source_label']}"]
    if item.get("app_name"):
        meta_parts.append(f"软件：{item['app_name']}")
    if item.get("sender"):
        meta_parts.append(f"发件人：{item['sender']}")
    lines = [header, "- **" + " ｜ ".join(meta_parts) + "**"]
    lines.append(f"- **摘要**：{item['summary']}")
    for kp in item["key_points"]:
        lines.append(f"  - {kp}")
    for act in item["action_items"]:
        mark = "x" if act in completed_set else " "
        lines.append(f"  - [{mark}] {act}")
    ent = item.get("entities") or {}
    ent_parts = []
    for k, lbl in [
        ("dates", "时间"),
        ("amounts", "金额"),
        ("people", "人物/机构"),
        ("locations", "地点"),
        ("codes", "编码/单号"),
        ("links", "链接"),
    ]:
        vals = ent.get(k) or []
        if vals:
            ent_parts.append(f"{lbl}：{'、'.join(vals)}")
    if ent_parts:
        lines.append("- **关键实体**：" + " ｜ ".join(ent_parts))
    lines.append(f"- **详情**：`items/{item['id']}.md`")
    lines.append("")
    return "\n".join(lines)


def create_pending_item(
    *,
    content_hash: str,
    source: str,
    app_name: str = "",
    project_name: str = "",
    sender: str = "",
    input_title: str = "",
    raw_content: str = "",
    received_at: str = "",
    model: str = "",
    image_bytes: bytes | None = None,
    image_ext: str = ".jpg",
) -> dict[str, Any]:
    """Persist an incoming item immediately with status='processing' for instant async ingest."""
    now = datetime.now(LOCAL_TZ)
    day_key = now.strftime("%Y-%m-%d")
    created_at = now.strftime("%Y-%m-%d %H:%M:%S")
    item_id = f"{now.strftime('%Y%m%d-%H%M%S')}-{uuid.uuid4().hex[:6]}"

    raw_day_dir = RAW_DIR / day_key
    raw_day_dir.mkdir(parents=True, exist_ok=True)
    raw_path = raw_day_dir / f"{item_id}.json"
    image_path = ""

    preview_title = input_title.strip() or (
        (raw_content.strip().splitlines()[0][:28] + ("…" if len(raw_content.strip()) > 28 else ""))
        if raw_content.strip()
        else "截图识别中..."
    )
    preview_summary = (
        raw_content.strip()[:140]
        if raw_content.strip()
        else "已接收图片，正在后台调用 AI 提取关键信息..."
    )
    group_key = compute_group_key(app_name, project_name, sender, source)

    with _WRITE_LOCK:
        if image_bytes:
            safe_ext = image_ext if image_ext.startswith(".") else f".{image_ext}"
            img_file = raw_day_dir / f"{item_id}{safe_ext}"
            img_file.write_bytes(image_bytes)
            image_path = str(img_file)

        raw_payload = {
            "id": item_id,
            "source": source,
            "app_name": app_name,
            "project_name": project_name,
            "sender": sender,
            "input_title": input_title,
            "raw_content": raw_content,
            "received_at": received_at,
            "created_at": created_at,
            "image_path": image_path,
            "status": "processing",
            "model": model,
        }
        raw_path.write_text(json.dumps(raw_payload, ensure_ascii=False, indent=2), encoding="utf-8")

        empty_entities = {"dates": [], "amounts": [], "people": [], "locations": [], "codes": [], "links": []}
        conn = _get_conn()
        try:
            conn.execute(
                """
                INSERT INTO items (
                    id, content_hash, source, app_name, project_name, group_key, sender, input_title, raw_content,
                    received_at, created_at, day_key, title, summary, category,
                    importance, is_noise, is_read, status, error_message,
                    key_points_json, action_items_json, completed_actions_json,
                    entities_json, tags_json, raw_path, image_path, md_path,
                    model, tokens_used
                ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
                """,
                (
                    item_id,
                    content_hash,
                    source,
                    app_name,
                    project_name,
                    group_key,
                    sender,
                    input_title,
                    raw_content,
                    received_at,
                    created_at,
                    day_key,
                    preview_title,
                    preview_summary,
                    "other",
                    "medium",
                    0,
                    0,
                    "processing",
                    "",
                    "[]",
                    "[]",
                    "[]",
                    json.dumps(empty_entities, ensure_ascii=False),
                    "[]",
                    str(raw_path),
                    image_path,
                    "",
                    model,
                    0,
                ),
            )
            row = conn.execute("SELECT * FROM items WHERE id = ?", (item_id,)).fetchone()
            item_dict = _row_to_dict(row)
            _sync_fts_row(conn, item_dict)
            conn.commit()
            return item_dict
        finally:
            conn.close()


def finalize_item_extraction(
    item_id: str,
    *,
    extracted: dict[str, Any],
    app_name: str = "",
    project_name: str = "",
    sender: str = "",
    model: str = "",
    tokens_used: int = 0,
) -> dict[str, Any] | None:
    """Update a pending/existing item with LLM extraction results and generate Markdown views."""
    with _WRITE_LOCK:
        conn = _get_conn()
        try:
            row = conn.execute("SELECT * FROM items WHERE id = ?", (item_id,)).fetchone()
            if not row:
                return None
            existing = _row_to_dict(row)
            old_category = existing["category"]
            old_day_key = existing["day_key"]

            final_app = app_name or existing["app_name"] or extracted.get("source_app") or ""
            final_project = project_name or existing["project_name"] or extracted.get("project_name") or ""
            final_sender = sender or existing["sender"] or extracted.get("sender") or ""
            raw_group = compute_group_key(final_app, final_project, final_sender, existing["source"])

            is_noise = bool(extracted["is_noise"])
            final_domain = extracted.get("domain", "noise" if is_noise else "life")
            if not is_noise:
                canonical_hint = (extracted.get("canonical_entity") or "").strip()
                ent_type = (extracted.get("entity_type") or "").strip().lower()
                if not ent_type:
                    ent_type = "project" if final_project else ("person" if final_sender and (not final_app or final_app.lower() in _MESSAGING_APPS) else "app")
                # Never feed container app names ("微信"/"信息"/"Antigravity") as person/project aliases!
                if final_project:
                    candidate = raw_group
                    aliases_in = [raw_group]
                else:
                    candidate = canonical_hint if (canonical_hint and canonical_hint.lower() not in _CONTAINER_APP_NAMES) else raw_group
                    aliases_in = [
                        x for x in (candidate, raw_group, final_sender)
                        if x and x.lower() not in _CONTAINER_APP_NAMES
                    ]
                resolved_ent = _resolve_entity_locked(
                    conn,
                    candidate_name=candidate,
                    aliases=aliases_in,
                    entity_type=ent_type,
                    domain=final_domain,
                )
                final_group = resolved_ent["canonical_name"] if resolved_ent else raw_group
            else:
                final_group = raw_group
            md_path = existing["md_path"]

            conn.execute(
                """
                UPDATE items SET
                    app_name = ?,
                    project_name = ?,
                    group_key = ?,
                    sender = ?,
                    title = ?,
                    summary = ?,
                    domain = ?,
                    category = ?,
                    notice_type = ?,
                    intent = ?,
                    importance = ?,
                    is_noise = ?,
                    status = 'ready',
                    error_message = '',
                    key_points_json = ?,
                    action_items_json = ?,
                    entities_json = ?,
                    tags_json = ?,
                    model = ?,
                    tokens_used = ?
                WHERE id = ?
                """,
                (
                    final_app,
                    final_project,
                    final_group,
                    final_sender,
                    extracted["title"],
                    extracted["summary"],
                    extracted.get("domain", "noise" if is_noise else "life"),
                    extracted["category"],
                    extracted.get("notice_type") or _CAT_TO_DEFAULT_NOTICE_TYPE.get(extracted["category"], "system"),
                    extracted.get("intent", "ignore" if is_noise else "fyi"),
                    extracted["importance"],
                    1 if is_noise else 0,
                    json.dumps(extracted["key_points"], ensure_ascii=False),
                    json.dumps(extracted["action_items"], ensure_ascii=False),
                    json.dumps(extracted["entities"], ensure_ascii=False),
                    json.dumps(extracted["tags"], ensure_ascii=False),
                    model or existing["model"],
                    int(tokens_used),
                    item_id,
                ),
            )

            updated_row = conn.execute("SELECT * FROM items WHERE id = ?", (item_id,)).fetchone()
            updated = _row_to_dict(updated_row)

            if not is_noise:
                md_file = ITEMS_DIR / f"{item_id}.md"
                md_file.write_text(_format_item_markdown(updated), encoding="utf-8")
                md_path = str(md_file)
                conn.execute("UPDATE items SET md_path = ? WHERE id = ?", (md_path, item_id))
                updated["md_path"] = md_path
            elif md_path:
                try:
                    Path(md_path).unlink(missing_ok=True)
                except Exception:
                    pass
                conn.execute("UPDATE items SET md_path = '' WHERE id = ?", (item_id,))
                updated["md_path"] = ""

            # Update raw JSON sidecar
            if updated["raw_path"]:
                try:
                    raw_file = Path(updated["raw_path"])
                    raw_obj = json.loads(raw_file.read_text(encoding="utf-8")) if raw_file.exists() else {}
                    raw_obj.update(
                        {
                            "app_name": final_app,
                            "project_name": final_project,
                            "sender": final_sender,
                            "status": "ready",
                            "extracted": extracted,
                            "model": updated["model"],
                            "tokens_used": int(tokens_used),
                        }
                    )
                    raw_file.write_text(json.dumps(raw_obj, ensure_ascii=False, indent=2), encoding="utf-8")
                except Exception:
                    pass

            _sync_fts_row(conn, updated)
            conn.commit()
            _rebuild_views_locked(conn, old_day_key, updated["category"])
            if old_category != updated["category"]:
                _rebuild_views_locked(conn, old_day_key, old_category)
            return updated
        finally:
            conn.close()


def fail_item_extraction(item_id: str, error_message: str) -> dict[str, Any] | None:
    with _WRITE_LOCK:
        conn = _get_conn()
        try:
            conn.execute(
                "UPDATE items SET status = 'failed', error_message = ? WHERE id = ?",
                (error_message[:500], item_id),
            )
            conn.commit()
            row = conn.execute("SELECT * FROM items WHERE id = ?", (item_id,)).fetchone()
            return _row_to_dict(row) if row else None
        finally:
            conn.close()


def save_item(
    *,
    content_hash: str,
    source: str,
    app_name: str = "",
    project_name: str = "",
    sender: str = "",
    input_title: str,
    raw_content: str,
    received_at: str,
    extracted: dict[str, Any],
    model: str,
    tokens_used: int,
    image_bytes: bytes | None = None,
    image_ext: str = ".jpg",
) -> dict[str, Any]:
    now = datetime.now(LOCAL_TZ)
    day_key = now.strftime("%Y-%m-%d")
    created_at = now.strftime("%Y-%m-%d %H:%M:%S")
    item_id = f"{now.strftime('%Y%m%d-%H%M%S')}-{uuid.uuid4().hex[:6]}"

    raw_day_dir = RAW_DIR / day_key
    raw_day_dir.mkdir(parents=True, exist_ok=True)
    raw_path = raw_day_dir / f"{item_id}.json"
    image_path = ""
    group_key = compute_group_key(app_name, project_name, sender, source)

    with _WRITE_LOCK:
        if image_bytes:
            safe_ext = image_ext if image_ext.startswith(".") else f".{image_ext}"
            img_file = raw_day_dir / f"{item_id}{safe_ext}"
            img_file.write_bytes(image_bytes)
            image_path = str(img_file)

        raw_payload = {
            "id": item_id,
            "source": source,
            "app_name": app_name,
            "project_name": project_name,
            "sender": sender,
            "input_title": input_title,
            "raw_content": raw_content,
            "received_at": received_at,
            "created_at": created_at,
            "image_path": image_path,
            "extracted": extracted,
            "model": model,
            "tokens_used": tokens_used,
        }
        raw_path.write_text(json.dumps(raw_payload, ensure_ascii=False, indent=2), encoding="utf-8")

        item_dict = {
            "id": item_id,
            "source": source,
            "source_label": SOURCE_LABELS.get(source, source),
            "app_name": app_name,
            "project_name": project_name,
            "group_key": group_key,
            "sender": sender,
            "input_title": input_title,
            "raw_content": raw_content,
            "received_at": received_at,
            "created_at": created_at,
            "day_key": day_key,
            "title": extracted["title"],
            "summary": extracted["summary"],
            "category": extracted["category"],
            "category_label": CATEGORY_LABELS.get(extracted["category"], extracted["category"]),
            "importance": extracted["importance"],
            "is_noise": bool(extracted["is_noise"]),
            "is_read": False,
            "status": "ready",
            "error_message": "",
            "key_points": extracted["key_points"],
            "action_items": extracted["action_items"],
            "completed_actions": [],
            "entities": extracted["entities"],
            "tags": extracted["tags"],
            "raw_path": str(raw_path),
            "image_path": image_path,
            "has_image": bool(image_path),
            "image_url": f"/api/items/{item_id}/image" if image_path else "",
            "md_path": "",
            "model": model,
            "tokens_used": tokens_used,
        }

        if not item_dict["is_noise"]:
            md_file = ITEMS_DIR / f"{item_id}.md"
            md_file.write_text(_format_item_markdown(item_dict), encoding="utf-8")
            item_dict["md_path"] = str(md_file)

            entry_md = _format_digest_entry(item_dict)

            daily_file = DAILY_DIR / f"{day_key}.md"
            if not daily_file.exists():
                daily_file.write_text(f"# {day_key} 关键信息汇总\n\n", encoding="utf-8")
            with daily_file.open("a", encoding="utf-8") as f:
                f.write(entry_md)

            cat_file = CATEGORY_DIR / f"{item_dict['category']}.md"
            if not cat_file.exists():
                cat_file.write_text(f"# {item_dict['category_label']} 归档\n\n", encoding="utf-8")
            with cat_file.open("a", encoding="utf-8") as f:
                f.write(f"<!-- {day_key} -->\n" + entry_md)

        conn = _get_conn()
        try:
            conn.execute(
                """
                INSERT INTO items (
                    id, content_hash, source, app_name, project_name, group_key, sender, input_title, raw_content,
                    received_at, created_at, day_key, title, summary, domain, category, notice_type, intent,
                    importance, is_noise, is_read, status, error_message,
                    key_points_json, action_items_json, completed_actions_json,
                    entities_json, tags_json, raw_path, image_path, md_path,
                    model, tokens_used
                ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
                """,
                (
                    item_dict["id"],
                    content_hash,
                    item_dict["source"],
                    item_dict["app_name"],
                    item_dict["project_name"],
                    item_dict["group_key"],
                    item_dict["sender"],
                    item_dict["input_title"],
                    item_dict["raw_content"],
                    item_dict["received_at"],
                    item_dict["created_at"],
                    item_dict["day_key"],
                    item_dict["title"],
                    item_dict["summary"],
                    extracted.get("domain", "noise" if item_dict["is_noise"] else "life"),
                    item_dict["category"],
                    extracted.get("notice_type") or _CAT_TO_DEFAULT_NOTICE_TYPE.get(item_dict["category"], "system"),
                    extracted.get("intent", "ignore" if item_dict["is_noise"] else "fyi"),
                    item_dict["importance"],
                    1 if item_dict["is_noise"] else 0,
                    0,
                    "ready",
                    "",
                    json.dumps(item_dict["key_points"], ensure_ascii=False),
                    json.dumps(item_dict["action_items"], ensure_ascii=False),
                    "[]",
                    json.dumps(item_dict["entities"], ensure_ascii=False),
                    json.dumps(item_dict["tags"], ensure_ascii=False),
                    item_dict["raw_path"],
                    item_dict["image_path"],
                    item_dict["md_path"],
                    item_dict["model"],
                    item_dict["tokens_used"],
                ),
            )
            _sync_fts_row(conn, item_dict)
            conn.commit()
        finally:
            conn.close()

    return item_dict


def update_item(item_id: str, updates: dict[str, Any]) -> dict[str, Any] | None:
    """Manually edit/reclassify an item or toggle action_item completion."""
    with _WRITE_LOCK:
        conn = _get_conn()
        try:
            row = conn.execute("SELECT * FROM items WHERE id = ?", (item_id,)).fetchone()
            if not row:
                return None
            cur = _row_to_dict(row)
            old_category = cur["category"]
            old_day_key = cur["day_key"]

            title = str(updates.get("title", cur["title"])).strip()[:80] or cur["title"]
            summary = str(updates.get("summary", cur["summary"])).strip() or cur["summary"]
            app_name = str(updates.get("app_name", cur["app_name"])).strip()[:60]
            project_name = str(updates.get("project_name", cur["project_name"])).strip()[:48]
            sender = str(updates.get("sender", cur["sender"])).strip()[:80]

            domain = str(updates.get("domain", cur["domain"])).strip().lower()
            if domain not in DOMAIN_LABELS:
                domain = cur["domain"]

            category = str(updates.get("category", cur["category"])).strip().lower()
            if category not in CATEGORY_LABELS:
                category = cur["category"]

            notice_type = str(updates.get("notice_type", cur["notice_type"])).strip().lower()
            if notice_type not in NOTICE_TYPE_LABELS:
                notice_type = cur["notice_type"]

            intent = str(updates.get("intent", cur["intent"])).strip().lower()
            if intent not in INTENT_LABELS:
                intent = cur["intent"]

            importance = str(updates.get("importance", cur["importance"])).strip().lower()
            if importance not in ("high", "medium", "low"):
                importance = cur["importance"]

            is_noise = bool(updates["is_noise"]) if "is_noise" in updates else cur["is_noise"]
            is_read = bool(updates["is_read"]) if "is_read" in updates else cur["is_read"]
            is_handled = bool(updates["is_handled"]) if "is_handled" in updates else cur["is_handled"]

            action_items = cur["action_items"]
            if "action_items" in updates and isinstance(updates["action_items"], list):
                action_items = [str(x).strip() for x in updates["action_items"] if str(x).strip()][:20]

            completed_actions = cur["completed_actions"]
            if "completed_actions" in updates and isinstance(updates["completed_actions"], list):
                completed_actions = [str(x).strip() for x in updates["completed_actions"] if str(x).strip()][:30]
            elif "toggle_action" in updates:
                act_text = str(updates["toggle_action"]).strip()
                if act_text:
                    cset = list(completed_actions)
                    if act_text in cset:
                        cset = [x for x in cset if x != act_text]
                    else:
                        cset.append(act_text)
                    completed_actions = cset

            tags = cur["tags"]
            if "tags" in updates and isinstance(updates["tags"], list):
                tags = [str(x).strip() for x in updates["tags"] if str(x).strip()][:10]

            group_key = compute_group_key(app_name, project_name, sender, cur["source"])

            conn.execute(
                """
                UPDATE items SET
                    title = ?,
                    summary = ?,
                    app_name = ?,
                    project_name = ?,
                    group_key = ?,
                    sender = ?,
                    domain = ?,
                    category = ?,
                    notice_type = ?,
                    intent = ?,
                    importance = ?,
                    is_noise = ?,
                    is_read = ?,
                    is_handled = ?,
                    action_items_json = ?,
                    completed_actions_json = ?,
                    tags_json = ?
                WHERE id = ?
                """,
                (
                    title,
                    summary,
                    app_name,
                    project_name,
                    group_key,
                    sender,
                    domain,
                    category,
                    notice_type,
                    intent,
                    importance,
                    1 if is_noise else 0,
                    1 if is_read else 0,
                    1 if is_handled else 0,
                    json.dumps(action_items, ensure_ascii=False),
                    json.dumps(completed_actions, ensure_ascii=False),
                    json.dumps(tags, ensure_ascii=False),
                    item_id,
                ),
            )
            new_row = conn.execute("SELECT * FROM items WHERE id = ?", (item_id,)).fetchone()
            updated = _row_to_dict(new_row)

            if not is_noise and updated["status"] == "ready":
                md_file = ITEMS_DIR / f"{item_id}.md"
                md_file.write_text(_format_item_markdown(updated), encoding="utf-8")
                if updated["md_path"] != str(md_file):
                    conn.execute("UPDATE items SET md_path = ? WHERE id = ?", (str(md_file), item_id))
                    updated["md_path"] = str(md_file)
            elif is_noise and updated["md_path"]:
                try:
                    Path(updated["md_path"]).unlink(missing_ok=True)
                except Exception:
                    pass
                conn.execute("UPDATE items SET md_path = '' WHERE id = ?", (item_id,))
                updated["md_path"] = ""

            _sync_fts_row(conn, updated)
            conn.commit()
            _rebuild_views_locked(conn, old_day_key, category)
            if old_category != category:
                _rebuild_views_locked(conn, old_day_key, old_category)
            return updated
        finally:
            conn.close()


_APP_CANONICAL_MAP: dict[str, str] = {
    "微信": "微信",
    "微信群聊": "微信",
    "群聊": "微信",
    "微信支付": "微信",
    "wechat": "微信",
    "企业微信": "企业微信",
    "wecom": "企业微信",
    "wxwork": "企业微信",
    "信息": "信息",
    "短信": "信息",
    "messages": "信息",
    "imessage": "信息",
    "sms": "信息",
    "美团": "美团",
    "美团外卖": "美团",
    "外卖平台": "美团",
    "antigravity": "Antigravity",
    "支付宝": "支付宝",
    "alipay": "支付宝",
    "电话": "电话",
    "phone": "电话",
    "邮件": "邮件",
    "mail": "邮件",
    "飞书": "飞书",
    "feishu": "飞书",
    "lark": "飞书",
    "钉钉": "钉钉",
    "dingtalk": "钉钉",
    "apple": "Apple",
}

_GENERIC_APP_NAMES = {"", "通知", "iphone 通知", "mac 通知", "系统通知", "其他", "未知"}


def _canonicalize_app_name(raw: str) -> str:
    s = (raw or "").strip()
    if not s:
        return ""
    low = s.lower()
    if low in _GENERIC_APP_NAMES:
        return ""
    return _APP_CANONICAL_MAP.get(low, s)


def _build_group_to_app_map(conn: sqlite3.Connection) -> dict[str, str]:
    """Infer dominant canonical app for each group_key from rows that have explicit app_name."""
    rows = conn.execute(
        """
        SELECT group_key, app_name, COUNT(*) AS c
        FROM items
        WHERE is_noise = 0 AND TRIM(COALESCE(app_name, '')) != ''
        GROUP BY group_key, app_name
        ORDER BY c DESC
        """
    ).fetchall()
    mapping: dict[str, str] = {}
    for r in rows:
        gk = (r["group_key"] or "").strip()
        if not gk or gk in mapping:
            continue
        canon = _canonicalize_app_name(r["app_name"] or "")
        if canon:
            mapping[gk] = canon
    return mapping


def _resolve_app_bucket(
    app_name: str,
    group_key: str,
    source: str,
    gk_to_app: dict[str, str],
) -> str:
    canon = _canonicalize_app_name(app_name)
    if canon:
        return canon
    gk = (group_key or "").strip()
    if " · " in gk:
        prefix = _canonicalize_app_name(gk.split(" · ", 1)[0])
        if prefix:
            return prefix
    if gk in gk_to_app:
        return gk_to_app[gk]
    src = (source or "").strip().lower()
    if src == "message":
        return "信息"
    if src == "email":
        return "邮件"
    if src in ("note", "clipboard", "screenshot"):
        return "手动录入"
    return "其他通知"


def _sub_channel_label(app_bucket: str, group_key: str) -> str:
    gk = (group_key or "").strip()
    prefix = f"{app_bucket} · "
    if gk.startswith(prefix) and len(gk) > len(prefix):
        return gk[len(prefix):].strip()
    return gk or app_bucket


def _resolve_group_keys_for_app(conn: sqlite3.Connection, app_group: str) -> list[str]:
    target = (app_group or "").strip()
    if not target:
        return []
    gk_to_app = _build_group_to_app_map(conn)
    rows = conn.execute(
        "SELECT DISTINCT group_key, app_name, source FROM items WHERE is_noise = 0"
    ).fetchall()
    matched: set[str] = set()
    for r in rows:
        gk = r["group_key"] or "其他项目"
        bucket = _resolve_app_bucket(r["app_name"] or "", gk, r["source"] or "", gk_to_app)
        if bucket == target:
            matched.add(gk)
    return sorted(matched)


def _build_filter_clauses(
    *,
    q: str = "",
    domain: str = "",
    category: str = "",
    notice_type: str = "",
    intent: str = "",
    source: str = "",
    importance: str = "",
    app_name: str = "",
    group_key: str = "",
    group_keys: list[str] | None = None,
    day_key: str = "",
    date_from: str = "",
    date_to: str = "",
    include_noise: bool = False,
    read_status: str = "",
    status: str = "",
    has_todos: bool = False,
    has_codes: bool = False,
) -> tuple[str, list[Any]]:
    clauses: list[str] = []
    params: list[Any] = []

    if not include_noise and notice_type not in ("otp", "ad"):
        clauses.append("is_noise = 0")
    if read_status == "unread":
        clauses.append("is_read = 0")
    elif read_status == "read":
        clauses.append("is_read = 1")
    if status:
        clauses.append("status = ?")
        params.append(status)
    if domain:
        clauses.append("domain = ?")
        params.append(domain)
    if category:
        clauses.append("category = ?")
        params.append(category)
    if notice_type:
        clauses.append("notice_type = ?")
        params.append(notice_type)
    if intent:
        clauses.append("intent = ?")
        params.append(intent)
    if source:
        clauses.append("source = ?")
        params.append(source)
    if importance:
        clauses.append("importance = ?")
        params.append(importance)
    if app_name:
        clauses.append("app_name LIKE ?")
        params.append(f"%{app_name}%")
    if group_key and group_key != "__ALL__":
        clauses.append("group_key = ?")
        params.append(group_key)
    elif group_keys is not None:
        if not group_keys:
            clauses.append("1 = 0")
        else:
            ph = ",".join("?" for _ in group_keys)
            clauses.append(f"group_key IN ({ph})")
            params.extend(group_keys)
    if day_key:
        clauses.append("day_key = ?")
        params.append(day_key)
    if date_from:
        clauses.append("day_key >= ?")
        params.append(date_from[:10])
    if date_to:
        clauses.append("day_key <= ?")
        params.append(date_to[:10])
    if has_todos:
        clauses.append("action_items_json != '[]' AND action_items_json != ''")
    if has_codes:
        clauses.append("entities_json LIKE '%\"codes\": [\"%'")

    if q:
        terms = [t.strip() for t in q.split() if t.strip()][:6]
        for term in terms:
            safe_fts = term.replace('"', '""')
            use_fts = (
                (_FTS_MODE == "trigram" and len(term) >= 3)
                or (_FTS_MODE == "unicode61" and term.isascii() and len(term) >= 2)
            )
            if use_fts:
                clauses.append("id IN (SELECT item_id FROM items_fts WHERE items_fts MATCH ?)")
                params.append(f'"{safe_fts}"')
            else:
                like = f"%{term}%"
                clauses.append(
                    "(title LIKE ? OR summary LIKE ? OR raw_content LIKE ? OR app_name LIKE ? "
                    "OR project_name LIKE ? OR group_key LIKE ? OR sender LIKE ? "
                    "OR key_points_json LIKE ? OR action_items_json LIKE ? "
                    "OR entities_json LIKE ? OR tags_json LIKE ?)"
                )
                params.extend([like] * 11)

    where_sql = ("WHERE " + " AND ".join(clauses)) if clauses else ""
    return where_sql, params


def query_items(
    *,
    q: str = "",
    domain: str = "",
    category: str = "",
    notice_type: str = "",
    intent: str = "",
    source: str = "",
    importance: str = "",
    app_name: str = "",
    group_key: str = "",
    app_group: str = "",
    day_key: str = "",
    date_from: str = "",
    date_to: str = "",
    include_noise: bool = False,
    read_status: str = "",
    status: str = "",
    has_todos: bool = False,
    has_codes: bool = False,
    limit: int = 50,
    offset: int = 0,
) -> tuple[list[dict[str, Any]], int]:
    conn = _get_conn()
    try:
        resolved_gks: list[str] | None = None
        if app_group and app_group != "__ALL__" and not (group_key and group_key != "__ALL__"):
            resolved_gks = _resolve_group_keys_for_app(conn, app_group)
        where_sql, params = _build_filter_clauses(
            q=q,
            domain=domain,
            category=category,
            notice_type=notice_type,
            intent=intent,
            source=source,
            importance=importance,
            app_name=app_name,
            group_key=group_key,
            group_keys=resolved_gks,
            day_key=day_key,
            date_from=date_from,
            date_to=date_to,
            include_noise=include_noise,
            read_status=read_status,
            status=status,
            has_todos=has_todos,
            has_codes=has_codes,
        )
        total = conn.execute(f"SELECT COUNT(*) FROM items {where_sql}", params).fetchone()[0]
        rows = conn.execute(
            f"SELECT * FROM items {where_sql} ORDER BY created_at DESC LIMIT ? OFFSET ?",
            [*params, limit, offset],
        ).fetchall()
        return [_row_to_dict(r) for r in rows], int(total)
    finally:
        conn.close()


def query_groups(
    *,
    q: str = "",
    domain: str = "",
    category: str = "",
    notice_type: str = "",
    intent: str = "",
    source: str = "",
    importance: str = "",
    app_name: str = "",
    day_key: str = "",
    date_from: str = "",
    date_to: str = "",
    include_noise: bool = False,
    read_status: str = "",
    status: str = "",
    has_todos: bool = False,
    has_codes: bool = False,
) -> dict[str, Any]:
    """Server-side aggregation of all conversation groups without any 150-item truncation."""
    where_sql, params = _build_filter_clauses(
        q=q,
        domain=domain,
        category=category,
        notice_type=notice_type,
        intent=intent,
        source=source,
        importance=importance,
        app_name=app_name,
        day_key=day_key,
        date_from=date_from,
        date_to=date_to,
        include_noise=include_noise,
        read_status=read_status,
        status=status,
        has_todos=has_todos,
        has_codes=has_codes,
    )
    conn = _get_conn()
    try:
        rows = conn.execute(
            f"""
            SELECT
                group_key,
                COUNT(*) AS cnt,
                SUM(CASE WHEN is_read = 0 THEN 1 ELSE 0 END) AS unread_cnt,
                SUM(CASE WHEN importance = 'high' THEN 1 ELSE 0 END) AS high_cnt,
                SUM(CASE WHEN status = 'processing' THEN 1 ELSE 0 END) AS processing_cnt,
                MAX(created_at) AS latest_time
            FROM items
            {where_sql}
            GROUP BY group_key
            ORDER BY latest_time DESC
            """,
            params,
        ).fetchall()

        groups: list[dict[str, Any]] = []
        total_items = 0
        total_unread = 0
        latest_all_time = ""
        latest_all_preview = "汇总所有项目的关键信息"

        gk_to_app = _build_group_to_app_map(conn)
        # Also fetch dominant app_name + source per group_key in current filtered result
        meta_rows = conn.execute(
            f"""
            SELECT group_key, app_name, source, COUNT(*) AS c
            FROM items
            {where_sql}
            GROUP BY group_key, app_name, source
            ORDER BY c DESC
            """,
            params,
        ).fetchall()
        gk_meta: dict[str, tuple[str, str]] = {}
        for mr in meta_rows:
            gk0 = mr["group_key"] or "其他项目"
            if gk0 not in gk_meta:
                gk_meta[gk0] = (mr["app_name"] or "", mr["source"] or "")

        app_buckets: dict[str, dict[str, Any]] = {}

        for r in rows:
            gk = r["group_key"] or "其他项目"
            cnt = int(r["cnt"] or 0)
            unread = int(r["unread_cnt"] or 0)
            high_cnt = int(r["high_cnt"] or 0)
            proc_cnt = int(r["processing_cnt"] or 0)
            latest_t = r["latest_time"] or ""
            total_items += cnt
            total_unread += unread

            # Fetch latest title/summary preview for this group
            preview_where = (where_sql + " AND group_key = ?") if where_sql else "WHERE group_key = ?"
            p_row = conn.execute(
                f"SELECT title, summary FROM items {preview_where} ORDER BY created_at DESC LIMIT 1",
                [*params, gk],
            ).fetchone()
            preview = ""
            if p_row:
                preview = p_row["title"] or p_row["summary"] or ""
            if latest_t > latest_all_time:
                latest_all_time = latest_t
                latest_all_preview = preview or latest_all_preview

            g_app_name, g_source = gk_meta.get(gk, ("", ""))
            app_bucket = _resolve_app_bucket(g_app_name, gk, g_source, gk_to_app)
            sub_label = _sub_channel_label(app_bucket, gk)

            groups.append(
                {
                    "key": gk,
                    "name": gk,
                    "app": app_bucket,
                    "label": sub_label,
                    "count": cnt,
                    "unread_count": unread,
                    "high_count": high_cnt,
                    "processing_count": proc_cnt,
                    "latest_time": latest_t,
                    "preview": preview,
                }
            )

            ab = app_buckets.get(app_bucket)
            if ab is None:
                ab = {
                    "app": app_bucket,
                    "count": 0,
                    "unread_count": 0,
                    "high_count": 0,
                    "processing_count": 0,
                    "latest_time": "",
                    "preview": "",
                    "sub_groups": [],
                }
                app_buckets[app_bucket] = ab
            ab["count"] += cnt
            ab["unread_count"] += unread
            ab["high_count"] += high_cnt
            ab["processing_count"] += proc_cnt
            if latest_t >= ab["latest_time"]:
                ab["latest_time"] = latest_t
                if preview:
                    ab["preview"] = preview
            ab["sub_groups"].append(
                {
                    "key": gk,
                    "label": sub_label,
                    "count": cnt,
                    "unread_count": unread,
                    "latest_time": latest_t,
                    "preview": preview,
                }
            )

        app_groups = sorted(
            app_buckets.values(),
            key=lambda x: (x["latest_time"], x["count"]),
            reverse=True,
        )
        for ab in app_groups:
            ab["sub_groups"].sort(key=lambda s: (s["unread_count"] > 0, s["latest_time"], s["count"]), reverse=True)

        return {
            "total_items": total_items,
            "total_unread": total_unread,
            "all_group": {
                "key": "__ALL__",
                "name": "全部汇总",
                "count": total_items,
                "unread_count": total_unread,
                "latest_time": latest_all_time,
                "preview": latest_all_preview,
            },
            "groups": groups,
            "app_groups": app_groups,
        }
    finally:
        conn.close()


def query_todos(*, include_completed: bool = True, limit: int = 120) -> list[dict[str, Any]]:
    conn = _get_conn()
    try:
        rows = conn.execute(
            """
            SELECT * FROM items
            WHERE is_noise = 0 AND action_items_json != '[]' AND action_items_json != ''
            ORDER BY created_at DESC
            LIMIT ?
            """,
            (limit,),
        ).fetchall()
        out: list[dict[str, Any]] = []
        for r in rows:
            item = _row_to_dict(r)
            done_set = set(item["completed_actions"])
            for action in item["action_items"]:
                is_done = action in done_set
                if not include_completed and is_done:
                    continue
                out.append(
                    {
                        "id": f"{item['id']}::{hashlib.md5(action.encode('utf-8')).hexdigest()[:8]}",
                        "item_id": item["id"],
                        "item_title": item["title"],
                        "group_key": item["group_key"],
                        "app_name": item["app_name"],
                        "importance": item["importance"],
                        "category_label": item["category_label"],
                        "created_at": item["created_at"],
                        "action": action,
                        "completed": is_done,
                    }
                )
        # Sort open items first, then high importance, then latest
        imp_rank = {"high": 0, "medium": 1, "low": 2}
        out.sort(key=lambda x: (1 if x["completed"] else 0, imp_rank.get(x["importance"], 1)), reverse=False)
        return out
    finally:
        conn.close()


_DEV_APPS = {
    "antigravity",
    "orca",
    "cursor",
    "claude",
    "codex",
    "vs code",
    "vscode",
    "windsurf",
    "xcode",
    "github",
    "gitlab",
    "terminal",
    "iterm",
    "iterm2",
    "warp",
}

_PICKUP_KEYWORDS = (
    "取件码",
    "提货码",
    "取货码",
    "凭码",
    "取件",
    "自提码",
    "取餐码",
    "核销码",
    "丰巢",
    "菜鸟",
    "驿站",
    "快递柜",
    "兔喜",
    "妈妈驿站",
    "近邻宝",
    "速递易",
    "蜂巢",
    "顺丰柜",
    "京东自提",
    "货架",
    "代收点",
)

_ORDER_KEYWORDS = (
    "快递",
    "包裹",
    "物流",
    "派送",
    "签收",
    "运单",
    "订单",
    "航班",
    "车次",
    "高铁",
    "火车",
    "机票",
    "登机",
    "预约",
    "顺丰",
    "中通",
    "圆通",
    "申通",
    "韵达",
    "极兔",
    "邮政",
    "ems",
    "京东物流",
    "美团",
    "饿了么",
)

_DEV_CODE_EXTS = (
    ".py",
    ".js",
    ".ts",
    ".tsx",
    ".jsx",
    ".md",
    ".json",
    ".yaml",
    ".yml",
    ".swift",
    ".html",
    ".css",
    ".sh",
    ".sql",
    ".txt",
    ".log",
)


def _looks_like_dev_artifact(code: str, item: dict[str, Any]) -> bool:
    c = (code or "").strip()
    if not c:
        return True
    low = c.lower()
    if "/" in c or "\\" in c or low.endswith(_DEV_CODE_EXTS):
        return True
    if low in {"main", "master", "dev", "develop", "head", "origin/main"}:
        return True
    app_low = (item.get("app_name") or "").strip().lower()
    has_project = bool((item.get("project_name") or "").strip())
    is_dev_source = has_project or app_low in _DEV_APPS
    if is_dev_source and item.get("category") != "order":
        return True
    # Pure lowercase hex string of length 7-12 or 40 (git commit hash) without digits-only pickup shape
    if len(c) in (7, 8, 9, 10, 11, 12, 40) and all(ch in "0123456789abcdef" for ch in low) and any(
        ch in "abcdef" for ch in low
    ):
        return True
    return False


def _classify_code(code: str, item: dict[str, Any]) -> str:
    if _looks_like_dev_artifact(code, item):
        return "other"

    blob = " ".join(
        [
            item.get("title") or "",
            item.get("summary") or "",
            item.get("raw_content") or "",
            item.get("sender") or "",
            item.get("app_name") or "",
        ]
    ).lower()
    cat = (item.get("category") or "").lower()

    if any(kw in blob for kw in _PICKUP_KEYWORDS):
        return "pickup"
    if cat == "order":
        # Short numeric / hyphenated code in an order item is almost always a pickup code
        stripped = code.strip().replace("-", "").replace(" ", "")
        if 3 <= len(stripped) <= 10 and stripped.isdigit():
            return "pickup"
        return "order"
    if cat == "schedule" or any(kw in blob for kw in _ORDER_KEYWORDS):
        return "order"
    return "other"


def query_codes_and_schedules(*, limit: int = 80) -> dict[str, list[dict[str, Any]]]:
    conn = _get_conn()
    try:
        scan_limit = max(int(limit), 200)
        rows = conn.execute(
            """
            SELECT * FROM items
            WHERE is_noise = 0 AND status = 'ready'
            ORDER BY created_at DESC
            LIMIT ?
            """,
            (scan_limit,),
        ).fetchall()
        pickup_codes: list[dict[str, Any]] = []
        order_codes: list[dict[str, Any]] = []
        other_codes: list[dict[str, Any]] = []
        decisions: list[dict[str, Any]] = []
        schedules: list[dict[str, Any]] = []
        for r in rows:
            item = _row_to_dict(r)
            ent = item["entities"] or {}

            # 1. Prefer AI-extracted structured pickup_codes / tracking_numbers directly (no hardcoding!)
            ai_pickups = ent.get("pickup_codes")
            ai_trackings = ent.get("tracking_numbers")
            has_ai_split = isinstance(ai_pickups, list) or isinstance(ai_trackings, list)

            if has_ai_split:
                for code in (ai_pickups or []):
                    pickup_codes.append(
                        {
                            "id": f"{item['id']}::pickup::{code}",
                            "item_id": item["id"],
                            "code": code,
                            "code_type": "pickup",
                            "title": item["title"],
                            "summary": item["summary"],
                            "domain": item["domain"],
                            "category": item["category"],
                            "app_name": item["app_name"],
                            "sender": item["sender"],
                            "group_key": item["group_key"],
                            "locations": ent.get("locations") or [],
                            "is_read": bool(item["is_read"]),
                            "is_handled": bool(item["is_handled"]),
                            "created_at": item["created_at"],
                        }
                    )
                for code in (ai_trackings or []):
                    order_codes.append(
                        {
                            "id": f"{item['id']}::order::{code}",
                            "item_id": item["id"],
                            "code": code,
                            "code_type": "order",
                            "title": item["title"],
                            "summary": item["summary"],
                            "domain": item["domain"],
                            "category": item["category"],
                            "app_name": item["app_name"],
                            "sender": item["sender"],
                            "group_key": item["group_key"],
                            "locations": ent.get("locations") or [],
                            "is_read": bool(item["is_read"]),
                            "is_handled": bool(item["is_handled"]),
                            "created_at": item["created_at"],
                        }
                    )
            else:
                # Fallback for legacy items not yet reclassified by AI
                for code in ent.get("codes") or []:
                    code_type = _classify_code(str(code), item)
                    entry = {
                        "id": f"{item['id']}::code::{code}",
                        "item_id": item["id"],
                        "code": code,
                        "code_type": code_type,
                        "title": item["title"],
                        "summary": item["summary"],
                        "domain": item["domain"],
                        "category": item["category"],
                        "app_name": item["app_name"],
                        "sender": item["sender"],
                        "group_key": item["group_key"],
                        "locations": ent.get("locations") or [],
                        "is_read": bool(item["is_read"]),
                        "is_handled": bool(item["is_handled"]),
                        "created_at": item["created_at"],
                    }
                    if code_type == "pickup":
                        pickup_codes.append(entry)
                    elif code_type == "order":
                        order_codes.append(entry)
                    else:
                        other_codes.append(entry)

            # 2. AI-flagged decisions / blocked items (need user input or immediate action)
            if item["category"] == "dev_blocked" or (
                item["domain"] == "dev" and item["intent"] == "act_now"
            ):
                decisions.append(
                    {
                        "id": f"{item['id']}::decision",
                        "item_id": item["id"],
                        "title": item["title"],
                        "summary": item["summary"],
                        "domain": item["domain"],
                        "category": item["category"],
                        "category_label": item["category_label"],
                        "group_key": item["group_key"],
                        "importance": item["importance"],
                        "is_read": bool(item["is_read"]),
                        "is_handled": bool(item["is_handled"]),
                        "action_items": item["action_items"],
                        "created_at": item["created_at"],
                    }
                )

            dates = ent.get("dates") or []
            if dates or item["category"] == "schedule":
                schedules.append(
                    {
                        "id": f"{item['id']}::sched",
                        "item_id": item["id"],
                        "title": item["title"],
                        "summary": item["summary"],
                        "dates": dates,
                        "locations": ent.get("locations") or [],
                        "app_name": item["app_name"],
                        "group_key": item["group_key"],
                        "importance": item["importance"],
                        "created_at": item["created_at"],
                    }
                )
        clean_codes = pickup_codes + order_codes
        return {
            "pickup_codes": pickup_codes[:50],
            "order_codes": order_codes[:50],
            "codes": clean_codes[:50],
            "other_codes": other_codes[:30],
            "decisions": decisions[:50],
            "schedules": schedules[:50],
        }
    finally:
        conn.close()


def get_ai_classification_rules() -> str:
    conn = _get_conn()
    try:
        row = conn.execute("SELECT value FROM kv_settings WHERE key = 'ai_classification_rules'").fetchone()
        return str(row["value"]) if row else ""
    finally:
        conn.close()


def set_ai_classification_rules(rules_text: str) -> str:
    cleaned = (rules_text or "").strip()[:4000]
    now = datetime.now(LOCAL_TZ).strftime("%Y-%m-%d %H:%M:%S")
    with _WRITE_LOCK:
        conn = _get_conn()
        try:
            conn.execute(
                """
                INSERT INTO kv_settings (key, value, updated_at)
                VALUES ('ai_classification_rules', ?, ?)
                ON CONFLICT(key) DO UPDATE SET value = excluded.value, updated_at = excluded.updated_at
                """,
                (cleaned, now),
            )
            conn.commit()
            return cleaned
        finally:
            conn.close()


def list_items_for_reclassify(*, item_ids: list[str] | None = None, limit: int = 80) -> list[dict[str, Any]]:
    conn = _get_conn()
    try:
        if item_ids:
            clean = [str(x).strip() for x in item_ids if str(x).strip()][:100]
            if not clean:
                return []
            placeholders = ",".join("?" for _ in clean)
            rows = conn.execute(
                f"SELECT * FROM items WHERE id IN ({placeholders}) ORDER BY created_at DESC",
                clean,
            ).fetchall()
        else:
            rows = conn.execute(
                "SELECT * FROM items ORDER BY created_at DESC LIMIT ?",
                (max(1, min(int(limit), 200)),),
            ).fetchall()
        return [_row_to_dict(r) for r in rows]
    finally:
        conn.close()


def get_item(item_id: str) -> dict[str, Any] | None:
    conn = _get_conn()
    try:
        row = conn.execute("SELECT * FROM items WHERE id = ?", (item_id,)).fetchone()
        return _row_to_dict(row) if row else None
    finally:
        conn.close()


def _rebuild_views_locked(conn: sqlite3.Connection, day_key: str, category: str) -> None:
    day_rows = conn.execute(
        "SELECT * FROM items WHERE is_noise = 0 AND status = 'ready' AND day_key = ? ORDER BY created_at ASC",
        (day_key,),
    ).fetchall()
    daily_file = DAILY_DIR / f"{day_key}.md"
    if not day_rows:
        daily_file.unlink(missing_ok=True)
    else:
        chunks = [f"# {day_key} 关键信息汇总\n\n"]
        for r in day_rows:
            chunks.append(_format_digest_entry(_row_to_dict(r)))
        daily_file.write_text("".join(chunks), encoding="utf-8")

    cat_rows = conn.execute(
        "SELECT * FROM items WHERE is_noise = 0 AND status = 'ready' AND category = ? ORDER BY created_at ASC",
        (category,),
    ).fetchall()
    cat_file = CATEGORY_DIR / f"{category}.md"
    if not cat_rows:
        cat_file.unlink(missing_ok=True)
    else:
        label = CATEGORY_LABELS.get(category, category)
        chunks = [f"# {label} 归档\n\n"]
        for r in cat_rows:
            d = _row_to_dict(r)
            chunks.append(f"<!-- {d['day_key']} -->\n" + _format_digest_entry(d))
        cat_file.write_text("".join(chunks), encoding="utf-8")


def delete_item(item_id: str) -> bool:
    with _WRITE_LOCK:
        conn = _get_conn()
        try:
            row = conn.execute(
                "SELECT raw_path, image_path, md_path, day_key, category, is_noise FROM items WHERE id = ?",
                (item_id,),
            ).fetchone()
            if not row:
                return False
            conn.execute("DELETE FROM items WHERE id = ?", (item_id,))
            _delete_fts_row(conn, item_id)
            conn.commit()
            if not row["is_noise"]:
                _rebuild_views_locked(conn, row["day_key"], row["category"])
        finally:
            conn.close()

        for col in ("raw_path", "image_path", "md_path"):
            fp = row[col]
            if fp:
                try:
                    Path(fp).unlink(missing_ok=True)
                except Exception:
                    pass
        return True


def get_stats() -> dict[str, Any]:
    today = datetime.now(LOCAL_TZ).strftime("%Y-%m-%d")
    conn = _get_conn()
    try:
        total_useful = conn.execute("SELECT COUNT(*) FROM items WHERE is_noise = 0").fetchone()[0]
        total_noise = conn.execute("SELECT COUNT(*) FROM items WHERE is_noise = 1").fetchone()[0]
        today_useful = conn.execute(
            "SELECT COUNT(*) FROM items WHERE is_noise = 0 AND day_key = ?", (today,)
        ).fetchone()[0]
        high_count = conn.execute(
            "SELECT COUNT(*) FROM items WHERE is_noise = 0 AND importance = 'high'"
        ).fetchone()[0]
        unread_useful = conn.execute(
            "SELECT COUNT(*) FROM items WHERE is_noise = 0 AND is_read = 0"
        ).fetchone()[0]
        processing_count = conn.execute(
            "SELECT COUNT(*) FROM items WHERE status = 'processing'"
        ).fetchone()[0]
        tokens = conn.execute("SELECT COALESCE(SUM(tokens_used), 0) FROM items").fetchone()[0]
        by_cat = {
            r["category"]: r["cnt"]
            for r in conn.execute(
                "SELECT category, COUNT(*) AS cnt FROM items WHERE is_noise = 0 GROUP BY category"
            ).fetchall()
        }
        by_notice_type = {
            (r["notice_type"] or _CAT_TO_DEFAULT_NOTICE_TYPE.get(r["category"], "system")): 0
            for r in conn.execute("SELECT DISTINCT notice_type, category FROM items").fetchall()
        }
        for r in conn.execute("SELECT notice_type, category, COUNT(*) AS cnt FROM items GROUP BY notice_type, category").fetchall():
            nt = r["notice_type"] or _CAT_TO_DEFAULT_NOTICE_TYPE.get(r["category"], "system")
            by_notice_type[nt] = by_notice_type.get(nt, 0) + int(r["cnt"] or 0)
        by_src = {
            r["source"]: r["cnt"]
            for r in conn.execute(
                "SELECT source, COUNT(*) AS cnt FROM items WHERE is_noise = 0 GROUP BY source"
            ).fetchall()
        }
        # Count open todos, pending pickups & pending dev decisions
        pending_todos = 0
        for r in conn.execute(
            "SELECT action_items_json, completed_actions_json FROM items WHERE is_noise = 0 AND action_items_json != '[]'"
        ).fetchall():
            acts = json.loads(r["action_items_json"] or "[]")
            done = set(json.loads(r["completed_actions_json"] or "[]"))
            pending_todos += sum(1 for a in acts if a not in done)

        pending_pickups = conn.execute(
            "SELECT COUNT(*) FROM items WHERE is_noise = 0 AND is_handled = 0 AND category = 'pickup'"
        ).fetchone()[0]
        pending_decisions = conn.execute(
            """
            SELECT COUNT(*) FROM items
            WHERE is_noise = 0 AND is_handled = 0
              AND (category = 'dev_blocked' OR (domain = 'dev' AND intent = 'act_now'))
            """
        ).fetchone()[0]

        latest_alert = conn.execute(
            """
            SELECT id, title, summary, group_key, domain, category, intent, importance, created_at
            FROM items
            WHERE is_noise = 0 AND status = 'ready' AND is_read = 0
              AND (importance = 'high' OR intent = 'act_now' OR category IN ('pickup', 'dev_blocked'))
            ORDER BY created_at DESC LIMIT 1
            """
        ).fetchone()
        latest_unread = conn.execute(
            """
            SELECT id, title, summary, group_key, domain, category, intent, importance, created_at
            FROM items
            WHERE is_noise = 0 AND status = 'ready' AND is_read = 0
            ORDER BY created_at DESC LIMIT 1
            """
        ).fetchone()

        return {
            "today": today,
            "total_useful": int(total_useful),
            "total_noise": int(total_noise),
            "today_useful": int(today_useful),
            "high_priority": int(high_count),
            "unread_useful": int(unread_useful),
            "processing_count": int(processing_count),
            "pending_todos": int(pending_todos),
            "pending_pickups": int(pending_pickups),
            "pending_decisions": int(pending_decisions),
            "total_tokens": int(tokens),
            "by_category": by_cat,
            "by_notice_type": by_notice_type,
            "by_source": by_src,
            "latest_unread_high": dict(latest_alert) if latest_alert else None,
            "latest_unread_alert": dict(latest_alert) if latest_alert else None,
            "latest_unread": dict(latest_unread) if latest_unread else None,
        }
    finally:
        conn.close()


def read_daily_digest(day_key: str) -> str:
    safe_day = "".join(c for c in day_key if c.isdigit() or c == "-")[:10]
    p = DAILY_DIR / f"{safe_day}.md"
    if not p.exists():
        return f"# {safe_day} 关键信息汇总\n\n（当日暂无关键信息记录）\n"
    return p.read_text(encoding="utf-8")


def read_category_md(category: str) -> str:
    safe_cat = "".join(c for c in category if c.isalnum() or c == "_")
    p = CATEGORY_DIR / f"{safe_cat}.md"
    if not p.exists():
        label = CATEGORY_LABELS.get(safe_cat, safe_cat)
        return f"# {label} 归档\n\n（暂无记录）\n"
    return p.read_text(encoding="utf-8")


def get_items_by_ids(item_ids: list[str]) -> list[dict[str, Any]]:
    clean = [str(x).strip() for x in item_ids if str(x).strip()][:80]
    if not clean:
        return []
    placeholders = ",".join("?" for _ in clean)
    conn = _get_conn()
    try:
        rows = conn.execute(
            f"SELECT * FROM items WHERE id IN ({placeholders}) ORDER BY created_at DESC",
            clean,
        ).fetchall()
        return [_row_to_dict(r) for r in rows]
    finally:
        conn.close()


def mark_app_group_read(app_group: str, is_read: bool = True) -> int:
    val = 1 if is_read else 0
    with _WRITE_LOCK:
        conn = _get_conn()
        try:
            gks = _resolve_group_keys_for_app(conn, app_group)
            if not gks:
                return 0
            ph = ",".join("?" for _ in gks)
            cur = conn.execute(
                f"UPDATE items SET is_read = ? WHERE group_key IN ({ph})",
                [val, *gks],
            )
            conn.commit()
            return int(cur.rowcount)
        finally:
            conn.close()


def mark_items_read(item_ids: list[str], is_read: bool = True) -> int:
    clean = [str(x).strip() for x in item_ids if str(x).strip()][:500]
    if not clean:
        return 0
    placeholders = ",".join("?" for _ in clean)
    val = 1 if is_read else 0
    with _WRITE_LOCK:
        conn = _get_conn()
        try:
            cur = conn.execute(
                f"UPDATE items SET is_read = ? WHERE id IN ({placeholders})",
                [val, *clean],
            )
            conn.commit()
            return int(cur.rowcount)
        finally:
            conn.close()


def mark_items_handled(item_ids: list[str], is_handled: bool = True) -> int:
    clean = [str(x).strip() for x in item_ids if str(x).strip()][:500]
    if not clean:
        return 0
    placeholders = ",".join("?" for _ in clean)
    val = 1 if is_handled else 0
    with _WRITE_LOCK:
        conn = _get_conn()
        try:
            cur = conn.execute(
                f"UPDATE items SET is_handled = ? WHERE id IN ({placeholders})",
                [val, *clean],
            )
            conn.commit()
            return int(cur.rowcount)
        finally:
            conn.close()


def mark_all_handled(*, category: str = "", is_handled: bool = True) -> int:
    val = 1 if is_handled else 0
    cat = (category or "").strip().lower()
    with _WRITE_LOCK:
        conn = _get_conn()
        try:
            if cat == "pickup":
                cur = conn.execute(
                    "UPDATE items SET is_handled = ? WHERE is_noise = 0 AND is_handled != ? AND (category = 'pickup' OR notice_type = 'pickup' OR entities_json LIKE '%\"pickup_codes\": [\"%')",
                    (val, val),
                )
            elif cat == "dev_blocked":
                cur = conn.execute(
                    "UPDATE items SET is_handled = ? WHERE is_noise = 0 AND is_handled != ? AND (category = 'dev_blocked' OR (domain = 'dev' AND intent = 'act_now'))",
                    (val, val),
                )
            elif cat:
                cur = conn.execute(
                    "UPDATE items SET is_handled = ? WHERE is_noise = 0 AND is_handled != ? AND category = ?",
                    (val, val, cat),
                )
            else:
                cur = conn.execute(
                    "UPDATE items SET is_handled = ? WHERE is_noise = 0 AND is_handled != ?",
                    (val, val),
                )
            conn.commit()
            return int(cur.rowcount)
        finally:
            conn.close()


def complete_all_todos() -> int:
    """Mark all open action_items across all non-noise items as completed."""
    with _WRITE_LOCK:
        conn = _get_conn()
        try:
            rows = conn.execute(
                "SELECT id, action_items_json, completed_actions_json FROM items WHERE is_noise = 0 AND action_items_json != '[]' AND action_items_json != ''"
            ).fetchall()
            completed_count = 0
            for r in rows:
                acts = json.loads(r["action_items_json"] or "[]")
                done = json.loads(r["completed_actions_json"] or "[]")
                done_set = set(done)
                missing = [a for a in acts if a not in done_set]
                if missing:
                    new_done = list(done) + missing
                    conn.execute(
                        "UPDATE items SET completed_actions_json = ?, is_handled = 1 WHERE id = ?",
                        (json.dumps(new_done, ensure_ascii=False), r["id"]),
                    )
                    completed_count += len(missing)
            conn.commit()
            return completed_count
        finally:
            conn.close()


def mark_group_read(group_key: str, is_read: bool = True) -> int:
    val = 1 if is_read else 0
    with _WRITE_LOCK:
        conn = _get_conn()
        try:
            if not group_key or group_key == "__ALL__":
                cur = conn.execute("UPDATE items SET is_read = ? WHERE is_read != ?", (val, val))
            else:
                cur = conn.execute(
                    "UPDATE items SET is_read = ? WHERE group_key = ? AND is_read != ?",
                    (val, group_key, val),
                )
            conn.commit()
            return int(cur.rowcount)
        finally:
            conn.close()


def mark_all_read(is_read: bool = True) -> int:
    return mark_group_read("__ALL__", is_read=is_read)


# MARK: - Persistent Chat History


def append_chat_message(
    group_key: str,
    role: str,
    content: str,
    tokens_used: int = 0,
) -> dict[str, Any]:
    gk = (group_key or "__ALL__").strip() or "__ALL__"
    msg_id = uuid.uuid4().hex
    now = datetime.now(LOCAL_TZ).strftime("%Y-%m-%d %H:%M:%S")
    with _WRITE_LOCK:
        conn = _get_conn()
        try:
            conn.execute(
                """
                INSERT INTO chat_messages (id, group_key, role, content, created_at, tokens_used)
                VALUES (?, ?, ?, ?, ?, ?)
                """,
                (msg_id, gk, role, content, now, int(tokens_used)),
            )
            conn.commit()
        finally:
            conn.close()
    return {
        "id": msg_id,
        "group_key": gk,
        "role": role,
        "content": content,
        "created_at": now,
        "tokens_used": int(tokens_used),
    }


def get_chat_history(group_key: str, limit: int = 60) -> list[dict[str, Any]]:
    gk = (group_key or "__ALL__").strip() or "__ALL__"
    conn = _get_conn()
    try:
        rows = conn.execute(
            """
            SELECT id, group_key, role, content, created_at, tokens_used
            FROM chat_messages
            WHERE group_key = ?
            ORDER BY created_at DESC, rowid DESC
            LIMIT ?
            """,
            (gk, limit),
        ).fetchall()
        return [dict(r) for r in reversed(rows)]
    finally:
        conn.close()


def clear_chat_history(group_key: str) -> int:
    gk = (group_key or "__ALL__").strip() or "__ALL__"
    with _WRITE_LOCK:
        conn = _get_conn()
        try:
            cur = conn.execute("DELETE FROM chat_messages WHERE group_key = ?", (gk,))
            conn.commit()
            return int(cur.rowcount)
        finally:
            conn.close()


# MARK: - Entity Registry & Adaptive TTL Decay

VALID_ENTITY_TYPES = {"person", "org", "project", "app", "other"}
_GENERIC_ENTITY_NAMES = {"其他项目", "其他", "iPhone 通知", "Mac 通知", "信息/短信", "邮件", "备忘录", "截图/图片", "剪贴板"}


def compute_entity_ttl_days(mention_count: int) -> float:
    """More frequent entities live longer: 1->14d, 2->28d, 4->42d, 8->56d, capped at 365d."""
    n = max(1, int(mention_count))
    return min(365.0, round(14.0 * (1.0 + math.log2(n)), 1))


def _norm_entity_key(name: str) -> str:
    # Strip spaces, punctuation, and decorative emoji so "孟祥旭" == "孟祥旭🗽"
    cleaned = re.sub(r"[\s·\-_/()（）\[\]【】]+", "", (name or "").strip())
    cleaned = re.sub(r"[^\w\u4e00-\u9fff]+", "", cleaned)
    return cleaned.lower()


def _entity_segments(name: str) -> list[str]:
    parts = re.split(r"[\s·\-_/()（）\[\]【】]+", (name or "").strip())
    out = []
    for p in parts:
        c = re.sub(r"[^\w\u4e00-\u9fff]+", "", p).strip().lower()
        if len(c) >= 2:
            out.append(c)
    return out


def _entity_row_to_dict(row: sqlite3.Row) -> dict[str, Any]:
    now = datetime.now(LOCAL_TZ)
    exp_str = row["expires_at"] or ""
    days_left = 0.0
    try:
        exp_dt = datetime.strptime(exp_str, "%Y-%m-%d %H:%M:%S").replace(tzinfo=LOCAL_TZ)
        days_left = round((exp_dt - now).total_seconds() / 86400.0, 1)
    except Exception:
        days_left = float(row["ttl_days"] or 14.0)
    return {
        "id": row["id"],
        "canonical_name": row["canonical_name"],
        "entity_type": row["entity_type"],
        "aliases": json.loads(row["aliases_json"] or "[]"),
        "domain": row["domain"],
        "mention_count": int(row["mention_count"] or 1),
        "first_seen_at": row["first_seen_at"],
        "last_seen_at": row["last_seen_at"],
        "ttl_days": float(row["ttl_days"] or 14.0),
        "expires_at": exp_str,
        "days_left": days_left,
        "pinned": bool(row["pinned"]),
    }


def _names_match_same_entity(a: str, b: str, a_type: str, b_type: str) -> bool:
    if (a or "").strip().lower() in _CONTAINER_APP_NAMES or (b or "").strip().lower() in _CONTAINER_APP_NAMES:
        return (a or "").strip().lower() == (b or "").strip().lower()
    na, nb = _norm_entity_key(a), _norm_entity_key(b)
    if not na or not nb:
        return False
    if na == nb:
        return True
    # Projects must match exact normalized key (never merge "Antigravity · xinfer" with "Antigravity · Home")
    if a_type == "project" or b_type == "project":
        return False
    # For person entities only: allow matching when one is a clean single-segment name contained in the other
    # e.g., "李方雨" matches "富邦华一 李方雨"
    if a_type == "person" and b_type == "person":
        segs_a = _entity_segments(a)
        segs_b = _entity_segments(b)
        if len(segs_a) == 1 and len(segs_a[0]) >= 2 and segs_a[0] in segs_b:
            return True
        if len(segs_b) == 1 and len(segs_b[0]) >= 2 and segs_b[0] in segs_a:
            return True
    return False


def _resolve_entity_locked(
    conn: sqlite3.Connection,
    *,
    candidate_name: str,
    aliases: list[str] | None = None,
    entity_type: str = "person",
    domain: str = "life",
    seen_at: datetime | None = None,
) -> dict[str, Any] | None:
    cand = (candidate_name or "").strip()[:64]
    if not cand or cand in _GENERIC_ENTITY_NAMES or cand.lower() in _CONTAINER_APP_NAMES:
        return None
    etype = entity_type if entity_type in VALID_ENTITY_TYPES else "other"
    dom = domain if domain in ("life", "dev") else "life"
    now = seen_at or datetime.now(LOCAL_TZ)
    now_str = now.strftime("%Y-%m-%d %H:%M:%S")

    # Only keep incoming aliases that actually match candidate_name (prevents cross-person pollution!)
    all_incoming = [cand]
    for nm in (aliases or []):
        s = (nm or "").strip()[:64]
        if not s or s in _GENERIC_ENTITY_NAMES or s.lower() in _CONTAINER_APP_NAMES:
            continue
        if s not in all_incoming and _names_match_same_entity(cand, s, etype, etype):
            all_incoming.append(s)

    rows = conn.execute("SELECT * FROM entities ORDER BY mention_count DESC, last_seen_at DESC").fetchall()
    matched_row: sqlite3.Row | None = None
    for r in rows:
        existing_names = [r["canonical_name"], *(json.loads(r["aliases_json"] or "[]"))]
        for inc in all_incoming:
            if any(_names_match_same_entity(inc, ex, etype, r["entity_type"]) for ex in existing_names):
                matched_row = r
                break
        if matched_row is not None:
            break

    if matched_row is not None:
        old_canonical = matched_row["canonical_name"]
        existing_aliases: list[str] = json.loads(matched_row["aliases_json"] or "[]")
        merged_names = [old_canonical]
        for nm in existing_aliases + all_incoming:
            if nm and nm.lower() not in _CONTAINER_APP_NAMES and nm not in merged_names:
                merged_names.append(nm)

        # Prefer the richer name when one contains the other (e.g. "富邦华一 李方雨" > "李方雨"),
        # and prefer the cleaner name without decorative emoji when normalized keys are identical ("孟祥旭" > "孟祥旭🗽")
        new_canonical = old_canonical
        if not bool(matched_row["pinned"]):
            for nm in all_incoming:
                if _norm_entity_key(nm) == _norm_entity_key(new_canonical):
                    if len(nm) < len(new_canonical):
                        new_canonical = nm
                elif len(nm) > len(new_canonical) and _names_match_same_entity(new_canonical, nm, matched_row["entity_type"], etype):
                    new_canonical = nm

        new_aliases = [nm for nm in merged_names if nm != new_canonical][:24]
        new_count = int(matched_row["mention_count"] or 1) + 1
        new_ttl = compute_entity_ttl_days(new_count)
        new_exp = (now + timedelta(days=new_ttl)).strftime("%Y-%m-%d %H:%M:%S")

        conn.execute(
            """
            UPDATE entities SET
                canonical_name = ?,
                aliases_json = ?,
                mention_count = ?,
                last_seen_at = ?,
                ttl_days = ?,
                expires_at = ?
            WHERE id = ?
            """,
            (
                new_canonical,
                json.dumps(new_aliases, ensure_ascii=False),
                new_count,
                now_str,
                new_ttl,
                new_exp,
                matched_row["id"],
            ),
        )
        names_to_rewrite = [nm for nm in [old_canonical, *new_aliases] if nm != new_canonical]
        if names_to_rewrite:
            ph = ",".join("?" for _ in names_to_rewrite)
            conn.execute(
                f"UPDATE items SET group_key = ? WHERE group_key IN ({ph})",
                [new_canonical, *names_to_rewrite],
            )
            conn.execute(
                f"UPDATE chat_messages SET group_key = ? WHERE group_key IN ({ph})",
                [new_canonical, *names_to_rewrite],
            )
        updated = conn.execute("SELECT * FROM entities WHERE id = ?", (matched_row["id"],)).fetchone()
        return _entity_row_to_dict(updated)

    ent_id = f"ent-{uuid.uuid4().hex[:10]}"
    init_ttl = compute_entity_ttl_days(1)
    init_exp = (now + timedelta(days=init_ttl)).strftime("%Y-%m-%d %H:%M:%S")
    init_aliases = [nm for nm in all_incoming if nm != cand][:24]
    conn.execute(
        """
        INSERT INTO entities (
            id, canonical_name, entity_type, aliases_json, domain,
            mention_count, first_seen_at, last_seen_at, ttl_days, expires_at, pinned
        ) VALUES (?, ?, ?, ?, ?, 1, ?, ?, ?, ?, 0)
        """,
        (
            ent_id,
            cand,
            etype,
            json.dumps(init_aliases, ensure_ascii=False),
            dom,
            now_str,
            now_str,
            init_ttl,
            init_exp,
        ),
    )
    created = conn.execute("SELECT * FROM entities WHERE id = ?", (ent_id,)).fetchone()
    return _entity_row_to_dict(created)


def list_active_entities(*, limit: int = 80) -> list[dict[str, Any]]:
    conn = _get_conn()
    try:
        rows = conn.execute(
            """
            SELECT * FROM entities
            ORDER BY pinned DESC, mention_count DESC, last_seen_at DESC
            LIMIT ?
            """,
            (max(1, min(int(limit), 300)),),
        ).fetchall()
        return [_entity_row_to_dict(r) for r in rows]
    finally:
        conn.close()


def format_entities_for_prompt(*, limit: int = 50) -> str:
    ents = list_active_entities(limit=limit)
    if not ents:
        return ""
    lines = []
    for e in ents:
        alias_part = f"（别名：{'、'.join(e['aliases'][:6])}）" if e["aliases"] else ""
        lines.append(f"- {e['canonical_name']} [{e['entity_type']}/{e['domain']}]{alias_part}")
    return "\n".join(lines)


def merge_entities(source_id: str, target_id: str) -> dict[str, Any] | None:
    if not source_id or not target_id or source_id == target_id:
        return None
    with _WRITE_LOCK:
        conn = _get_conn()
        try:
            src = conn.execute("SELECT * FROM entities WHERE id = ?", (source_id,)).fetchone()
            tgt = conn.execute("SELECT * FROM entities WHERE id = ?", (target_id,)).fetchone()
            if not src or not tgt:
                return None

            canonical = tgt["canonical_name"]
            aliases = list(json.loads(tgt["aliases_json"] or "[]"))
            for nm in [src["canonical_name"], *json.loads(src["aliases_json"] or "[]")]:
                if nm and nm != canonical and nm not in aliases:
                    aliases.append(nm)

            total_mentions = int(tgt["mention_count"] or 1) + int(src["mention_count"] or 1)
            new_ttl = compute_entity_ttl_days(total_mentions)
            now = datetime.now(LOCAL_TZ)
            now_str = now.strftime("%Y-%m-%d %H:%M:%S")
            new_exp = (now + timedelta(days=new_ttl)).strftime("%Y-%m-%d %H:%M:%S")
            pinned = 1 if (tgt["pinned"] or src["pinned"]) else 0

            conn.execute(
                """
                UPDATE entities SET
                    aliases_json = ?,
                    mention_count = ?,
                    last_seen_at = ?,
                    ttl_days = ?,
                    expires_at = ?,
                    pinned = ?
                WHERE id = ?
                """,
                (json.dumps(aliases[:30], ensure_ascii=False), total_mentions, now_str, new_ttl, new_exp, pinned, target_id),
            )
            conn.execute("DELETE FROM entities WHERE id = ?", (source_id,))

            rewrites = [src["canonical_name"], *json.loads(src["aliases_json"] or "[]")]
            rewrites = [x for x in rewrites if x and x != canonical]
            if rewrites:
                ph = ",".join("?" for _ in rewrites)
                conn.execute(f"UPDATE items SET group_key = ? WHERE group_key IN ({ph})", [canonical, *rewrites])
                conn.execute(f"UPDATE chat_messages SET group_key = ? WHERE group_key IN ({ph})", [canonical, *rewrites])

            conn.commit()
            updated = conn.execute("SELECT * FROM entities WHERE id = ?", (target_id,)).fetchone()
            return _entity_row_to_dict(updated) if updated else None
        finally:
            conn.close()


def set_entity_pinned(entity_id: str, pinned: bool) -> dict[str, Any] | None:
    with _WRITE_LOCK:
        conn = _get_conn()
        try:
            cur = conn.execute("UPDATE entities SET pinned = ? WHERE id = ?", (1 if pinned else 0, entity_id))
            if cur.rowcount == 0:
                return None
            conn.commit()
            row = conn.execute("SELECT * FROM entities WHERE id = ?", (entity_id,)).fetchone()
            return _entity_row_to_dict(row) if row else None
        finally:
            conn.close()


def cleanup_expired_entities() -> int:
    """Remove expired, non-pinned entities from the active entity registry (preserves archived items)."""
    now_str = datetime.now(LOCAL_TZ).strftime("%Y-%m-%d %H:%M:%S")
    with _WRITE_LOCK:
        conn = _get_conn()
        try:
            cur = conn.execute(
                "DELETE FROM entities WHERE pinned = 0 AND expires_at < ?",
                (now_str,),
            )
            conn.commit()
            return int(cur.rowcount)
        finally:
            conn.close()


def rebuild_entities_and_groups() -> dict[str, int]:
    """Cleanly rebuild entities & items.group_key from each item's true metadata (fixes any polluted aliases)."""
    with _WRITE_LOCK:
        conn = _get_conn()
        try:
            conn.execute("DELETE FROM entities")
            rows = conn.execute(
                """
                SELECT id, source, app_name, project_name, sender, raw_content, domain, is_noise, status, created_at
                FROM items
                ORDER BY created_at ASC
                """
            ).fetchall()
            rebuilt = 0
            for r in rows:
                raw_lines = [ln.strip() for ln in (r["raw_content"] or "").splitlines() if ln.strip()]
                app = (r["app_name"] or "").strip()
                proj = (r["project_name"] or "").strip()
                snd = (r["sender"] or "").strip()
                # For WeChat group chats whose raw first line is the group name (and second line is "成员: 内容"),
                # preserve the group chat name as the entity key!
                chat_group = ""
                if not proj and len(raw_lines) >= 2 and (":" in raw_lines[1] or "：" in raw_lines[1]):
                    first_ln = raw_lines[0]
                    if 2 <= len(first_ln) <= 32 and first_ln != snd:
                        chat_group = first_ln

                if proj:
                    base_gk = compute_group_key(app, proj, snd, r["source"])
                    etype = "project"
                elif chat_group:
                    base_gk = chat_group
                    etype = "org"
                else:
                    base_gk = compute_group_key(app, proj, snd, r["source"])
                    etype = "person" if snd and (not app or app.lower() in _MESSAGING_APPS) else "app"

                final_gk = base_gk
                if not bool(r["is_noise"]) and r["status"] == "ready":
                    seen_dt = None
                    try:
                        seen_dt = datetime.strptime(r["created_at"], "%Y-%m-%d %H:%M:%S").replace(tzinfo=LOCAL_TZ)
                    except Exception:
                        seen_dt = None
                    ent = _resolve_entity_locked(
                        conn,
                        candidate_name=base_gk,
                        aliases=[base_gk],
                        entity_type=etype,
                        domain=r["domain"] or "life",
                        seen_at=seen_dt,
                    )
                    if ent:
                        final_gk = ent["canonical_name"]

                conn.execute("UPDATE items SET group_key = ? WHERE id = ?", (final_gk, r["id"]))
                rebuilt += 1
            conn.commit()
            ent_cnt = conn.execute("SELECT COUNT(*) FROM entities").fetchone()[0]
            return {"rebuilt_items": rebuilt, "entities_count": int(ent_cnt)}
        finally:
            conn.close()


def bootstrap_entities_from_items() -> dict[str, int]:
    """Rebuild entity registry & group_keys cleanly from item metadata."""
    return rebuild_entities_and_groups()
