from __future__ import annotations

import hashlib
import json
import sqlite3
import threading
import uuid
from datetime import datetime
from pathlib import Path
from typing import Any

from .config import CATEGORY_DIR, DAILY_DIR, DB_PATH, ITEMS_DIR, LOCAL_TZ, RAW_DIR

_WRITE_LOCK = threading.Lock()

CATEGORY_LABELS = {
    "schedule": "日程与约定",
    "todo": "待办事项",
    "finance": "账单与财务",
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
    "email": "邮件",
    "note": "备忘录",
    "screenshot": "截图/图片",
    "clipboard": "剪贴板",
    "other": "其他",
}


def _get_conn() -> sqlite3.Connection:
    conn = sqlite3.connect(str(DB_PATH), timeout=30.0)
    conn.row_factory = sqlite3.Row
    conn.execute("PRAGMA journal_mode=WAL;")
    return conn


def init_db() -> None:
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
                    sender TEXT DEFAULT "",
                    input_title TEXT DEFAULT "",
                    raw_content TEXT DEFAULT "",
                    received_at TEXT DEFAULT "",
                    created_at TEXT NOT NULL,
                    day_key TEXT NOT NULL,
                    title TEXT NOT NULL,
                    summary TEXT NOT NULL,
                    category TEXT NOT NULL,
                    importance TEXT NOT NULL,
                    is_noise INTEGER NOT NULL DEFAULT 0,
                    is_read INTEGER NOT NULL DEFAULT 0,
                    key_points_json TEXT NOT NULL,
                    action_items_json TEXT NOT NULL,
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
            conn.execute("CREATE INDEX IF NOT EXISTS idx_items_created ON items(created_at DESC);")
            conn.execute("CREATE INDEX IF NOT EXISTS idx_items_day ON items(day_key);")
            conn.execute("CREATE INDEX IF NOT EXISTS idx_items_category ON items(category);")
            conn.execute("CREATE INDEX IF NOT EXISTS idx_items_noise ON items(is_noise);")
            cols = {r[1] for r in conn.execute("PRAGMA table_info(items)").fetchall()}
            if "app_name" not in cols:
                conn.execute("ALTER TABLE items ADD COLUMN app_name TEXT DEFAULT ''")
            if "project_name" not in cols:
                conn.execute("ALTER TABLE items ADD COLUMN project_name TEXT DEFAULT ''")
            if "is_read" not in cols:
                conn.execute("ALTER TABLE items ADD COLUMN is_read INTEGER NOT NULL DEFAULT 0")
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
    return {
        "id": row["id"],
        "source": row["source"],
        "source_label": SOURCE_LABELS.get(row["source"], row["source"]),
        "app_name": row["app_name"] if "app_name" in row.keys() else "",
        "project_name": row["project_name"] if "project_name" in row.keys() else "",
        "sender": row["sender"],
        "input_title": row["input_title"],
        "raw_content": row["raw_content"],
        "received_at": row["received_at"],
        "created_at": row["created_at"],
        "day_key": row["day_key"],
        "title": row["title"],
        "summary": row["summary"],
        "category": row["category"],
        "category_label": CATEGORY_LABELS.get(row["category"], row["category"]),
        "importance": row["importance"],
        "is_noise": bool(row["is_noise"]),
        "is_read": bool(row["is_read"]) if "is_read" in row.keys() else False,
        "key_points": json.loads(row["key_points_json"] or "[]"),
        "action_items": json.loads(row["action_items_json"] or "[]"),
        "entities": json.loads(row["entities_json"] or "{}"),
        "tags": json.loads(row["tags_json"] or "[]"),
        "raw_path": row["raw_path"],
        "image_path": row["image_path"],
        "md_path": row["md_path"],
        "model": row["model"],
        "tokens_used": row["tokens_used"],
    }


def find_by_hash(content_hash: str) -> dict[str, Any] | None:
    conn = _get_conn()
    try:
        row = conn.execute("SELECT * FROM items WHERE content_hash = ?", (content_hash,)).fetchone()
        return _row_to_dict(row) if row else None
    finally:
        conn.close()


def _format_item_markdown(item: dict[str, Any]) -> str:
    tags_yaml = ", ".join(json.dumps(t, ensure_ascii=False) for t in item["tags"])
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
        f"- **来源渠道**：{item['source_label']}" + (f" ｜ **来源软件**：{item['app_name']}" if item.get("app_name") else "") + (f" ｜ **发件人**：{item['sender']}" if item.get("sender") else ""),
        f"- **分类**：{item['category_label']} ｜ **重要度**：{item['importance']}",
        f"- **记录时间**：{item['created_at']}" + (f" ｜ **原始时间**：{item['received_at']}" if item["received_at"] else ""),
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
            lines.append(f"- [ ] {act}")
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
        lines.append(f"  - [ ] {act}")
    ent = item.get("entities") or {}
    ent_parts = []
    for k, lbl in [("dates", "时间"), ("amounts", "金额"), ("people", "人物/机构"), ("locations", "地点"), ("codes", "编码/单号"), ("links", "链接")]:
        vals = ent.get(k) or []
        if vals:
            ent_parts.append(f"{lbl}：{'、'.join(vals)}")
    if ent_parts:
        lines.append("- **关键实体**：" + " ｜ ".join(ent_parts))
    lines.append(f"- **详情**：`items/{item['id']}.md`")
    lines.append("")
    return "\n".join(lines)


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
            "key_points": extracted["key_points"],
            "action_items": extracted["action_items"],
            "entities": extracted["entities"],
            "tags": extracted["tags"],
            "raw_path": str(raw_path),
            "image_path": image_path,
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
                    id, content_hash, source, app_name, project_name, sender, input_title, raw_content,
                    received_at, created_at, day_key, title, summary, category,
                    importance, is_noise, key_points_json, action_items_json,
                    entities_json, tags_json, raw_path, image_path, md_path,
                    model, tokens_used
                ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
                """,
                (
                    item_dict["id"],
                    content_hash,
                    item_dict["source"],
                    item_dict["app_name"],
                    item_dict["project_name"],
                    item_dict["sender"],
                    item_dict["input_title"],
                    item_dict["raw_content"],
                    item_dict["received_at"],
                    item_dict["created_at"],
                    item_dict["day_key"],
                    item_dict["title"],
                    item_dict["summary"],
                    item_dict["category"],
                    item_dict["importance"],
                    1 if item_dict["is_noise"] else 0,
                    json.dumps(item_dict["key_points"], ensure_ascii=False),
                    json.dumps(item_dict["action_items"], ensure_ascii=False),
                    json.dumps(item_dict["entities"], ensure_ascii=False),
                    json.dumps(item_dict["tags"], ensure_ascii=False),
                    item_dict["raw_path"],
                    item_dict["image_path"],
                    item_dict["md_path"],
                    item_dict["model"],
                    item_dict["tokens_used"],
                ),
            )
            conn.commit()
        finally:
            conn.close()

    return item_dict


def query_items(
    *,
    q: str = "",
    category: str = "",
    source: str = "",
    importance: str = "",
    app_name: str = "",
    day_key: str = "",
    date_from: str = "",
    date_to: str = "",
    include_noise: bool = False,
    read_status: str = "",
    limit: int = 50,
    offset: int = 0,
) -> tuple[list[dict[str, Any]], int]:
    clauses: list[str] = []
    params: list[Any] = []

    if not include_noise:
        clauses.append("is_noise = 0")
    if read_status == "unread":
        clauses.append("is_read = 0")
    elif read_status == "read":
        clauses.append("is_read = 1")
    if category:
        clauses.append("category = ?")
        params.append(category)
    if source:
        clauses.append("source = ?")
        params.append(source)
    if importance:
        clauses.append("importance = ?")
        params.append(importance)
    if app_name:
        clauses.append("app_name LIKE ?")
        params.append(f"%{app_name}%")
    if day_key:
        clauses.append("day_key = ?")
        params.append(day_key)
    if date_from:
        clauses.append("day_key >= ?")
        params.append(date_from[:10])
    if date_to:
        clauses.append("day_key <= ?")
        params.append(date_to[:10])
    if q:
        like = f"%{q}%"
        clauses.append(
            "(title LIKE ? OR summary LIKE ? OR raw_content LIKE ? OR app_name LIKE ? OR project_name LIKE ? OR sender LIKE ? "
            "OR key_points_json LIKE ? OR action_items_json LIKE ? OR entities_json LIKE ? OR tags_json LIKE ?)"
        )
        params.extend([like] * 10)

    where_sql = ("WHERE " + " AND ".join(clauses)) if clauses else ""
    conn = _get_conn()
    try:
        total = conn.execute(f"SELECT COUNT(*) FROM items {where_sql}", params).fetchone()[0]
        rows = conn.execute(
            f"SELECT * FROM items {where_sql} ORDER BY created_at DESC LIMIT ? OFFSET ?",
            [*params, limit, offset],
        ).fetchall()
        return [_row_to_dict(r) for r in rows], int(total)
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
        "SELECT * FROM items WHERE is_noise = 0 AND day_key = ? ORDER BY created_at ASC",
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
        "SELECT * FROM items WHERE is_noise = 0 AND category = ? ORDER BY created_at ASC",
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
        tokens = conn.execute("SELECT COALESCE(SUM(tokens_used), 0) FROM items").fetchone()[0]
        by_cat = {
            r["category"]: r["cnt"]
            for r in conn.execute(
                "SELECT category, COUNT(*) AS cnt FROM items WHERE is_noise = 0 GROUP BY category"
            ).fetchall()
        }
        by_src = {
            r["source"]: r["cnt"]
            for r in conn.execute(
                "SELECT source, COUNT(*) AS cnt FROM items WHERE is_noise = 0 GROUP BY source"
            ).fetchall()
        }
        return {
            "today": today,
            "total_useful": int(total_useful),
            "total_noise": int(total_noise),
            "today_useful": int(today_useful),
            "high_priority": int(high_count),
            "unread_useful": int(unread_useful),
            "total_tokens": int(tokens),
            "by_category": by_cat,
            "by_source": by_src,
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


def mark_all_read(is_read: bool = True) -> int:
    val = 1 if is_read else 0
    with _WRITE_LOCK:
        conn = _get_conn()
        try:
            cur = conn.execute("UPDATE items SET is_read = ? WHERE is_read != ?", (val, val))
            conn.commit()
            return int(cur.rowcount)
        finally:
            conn.close()
