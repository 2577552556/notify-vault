from __future__ import annotations

import asyncio
import base64
import hmac
import json
import logging
import mimetypes
from datetime import datetime
from pathlib import Path
from typing import Any

from fastapi import Depends, FastAPI, HTTPException, Query, Request, Response
from fastapi.responses import FileResponse, PlainTextResponse, StreamingResponse

from .auth import (
    authenticate,
    change_password,
    check_rate_limit,
    clear_login_failures,
    init_auth,
    record_login_failure,
    verify_session_token,
)
from .config import DEEPSEEK_MODEL, LOCAL_TZ, VAULT_TOKEN
from .extractor import chat_with_vault, extract_key_info, stream_chat_with_vault
from .storage import (
    CATEGORY_LABELS,
    DOMAIN_LABELS,
    INTENT_LABELS,
    NOTICE_TYPE_LABELS,
    SOURCE_LABELS,
    append_chat_message,
    bootstrap_entities_from_items,
    cleanup_expired_entities,
    clear_chat_history,
    complete_all_todos,
    compute_content_hash,
    create_pending_item,
    delete_item,
    fail_item_extraction,
    finalize_item_extraction,
    find_by_hash,
    find_recent_duplicate,
    format_entities_for_prompt,
    get_ai_classification_rules,
    get_chat_history,
    get_item,
    get_items_by_ids,
    get_stats,
    init_db,
    list_active_entities,
    list_items_for_reclassify,
    mark_all_handled,
    mark_all_read,
    mark_app_group_read,
    mark_group_read,
    mark_items_handled,
    mark_items_read,
    merge_entities,
    query_codes_and_schedules,
    query_groups,
    query_items,
    query_todos,
    read_category_md,
    read_daily_digest,
    save_item,
    set_ai_classification_rules,
    set_entity_pinned,
    update_item,
)

logger = logging.getLogger("uvicorn.error")
STATIC_DIR = Path(__file__).parent / "static"
MAX_IMAGE_BYTES = 10 * 1024 * 1024  # 10 MB
_INFLIGHT_LOCKS: dict[str, asyncio.Lock] = {}
_BG_TASKS: set[asyncio.Task[Any]] = set()
_EXTRACT_SEM = asyncio.Semaphore(4)

app = FastAPI(
    title="Notify Vault（关键信息提取库）",
    description="严格只读个人通知与碎片归档服务：支持异步秒级入库、多模态识图、SQLite FTS5 检索、待办/单号管理与 SSE 流式 AI 问答。",
    version="2.0.0",
)


async def _entity_cleanup_loop() -> None:
    while True:
        await asyncio.sleep(60 * 60 * 6)  # Every 6 hours
        try:
            removed = cleanup_expired_entities()
            if removed:
                logger.info("Periodic entity cleanup removed %d expired entities", removed)
        except Exception as exc:
            logger.warning("Periodic entity cleanup error: %s", exc)


@app.on_event("startup")
async def _startup() -> None:
    init_db()
    init_auth()
    cleanup_expired_entities()
    task = asyncio.create_task(_entity_cleanup_loop())
    _BG_TASKS.add(task)
    task.add_done_callback(_BG_TASKS.discard)


def _track_task(task: asyncio.Task[Any]) -> None:
    _BG_TASKS.add(task)
    task.add_done_callback(_BG_TASKS.discard)


def _extract_bearer_or_query(request: Request) -> str:
    auth = request.headers.get("authorization", "").strip()
    if auth.lower().startswith("bearer "):
        return auth[7:].strip()
    api_key = request.headers.get("x-api-key", "").strip()
    if api_key:
        return api_key
    query_token = request.query_params.get("token", "").strip()
    if query_token:
        return query_token
    return ""


def _extract_session_token(request: Request) -> str:
    cookie_session = request.cookies.get("vault_session", "").strip()
    if cookie_session:
        return cookie_session
    auth = request.headers.get("authorization", "").strip()
    if auth.lower().startswith("bearer "):
        return auth[7:].strip()
    return ""


def require_user(request: Request) -> str:
    sess = _extract_session_token(request)
    username = verify_session_token(sess)
    if not username:
        raise HTTPException(status_code=401, detail="请先使用账号和密码登录")
    return username


def require_auth(request: Request) -> str:
    return require_user(request)


def require_ingest_auth(request: Request) -> str:
    sess = _extract_session_token(request)
    username = verify_session_token(sess)
    if username:
        return username
    provided = _extract_bearer_or_query(request)
    if VAULT_TOKEN and provided and hmac.compare_digest(provided, VAULT_TOKEN):
        return "shortcut_token"
    raise HTTPException(status_code=401, detail="未授权：请登录或提供有效的快捷指令令牌")


@app.get("/health")
def health() -> dict[str, Any]:
    return {
        "status": "ok",
        "version": "2.0.0",
        "mode": "extract_only_no_outbound_messaging",
        "model": DEEPSEEK_MODEL,
        "time": datetime.now(LOCAL_TZ).strftime("%Y-%m-%d %H:%M:%S"),
    }


@app.post("/api/auth/login")
async def login(request: Request, response: Response) -> dict[str, Any]:
    client_ip = (request.client.host if request.client else "unknown") or "unknown"
    if not check_rate_limit(client_ip):
        raise HTTPException(status_code=429, detail="尝试次数过多，请 1 分钟后再试")
    try:
        body = await request.json()
    except Exception as exc:
        raise HTTPException(status_code=400, detail="无效请求") from exc
    username = str(body.get("username", "")).strip()
    password = str(body.get("password", ""))
    ok, session_token = authenticate(username, password)
    if not ok:
        record_login_failure(client_ip)
        raise HTTPException(status_code=401, detail="账号或密码错误")
    clear_login_failures(client_ip)
    response.set_cookie(
        key="vault_session",
        value=session_token,
        httponly=True,
        samesite="lax",
        max_age=60 * 60 * 24 * 7,
    )
    response.delete_cookie("vault_token")
    return {"ok": True, "username": username, "session_token": session_token}


@app.post("/api/auth/change-password")
async def api_change_password(
    request: Request,
    response: Response,
    username: str = Depends(require_user),
) -> dict[str, Any]:
    try:
        body = await request.json()
    except Exception as exc:
        raise HTTPException(status_code=400, detail="无效请求") from exc
    current_password = str(body.get("current_password", ""))
    new_password = str(body.get("new_password", ""))
    ok, msg, new_session = change_password(current_password, new_password)
    if not ok:
        raise HTTPException(status_code=400, detail=msg)
    response.set_cookie(
        key="vault_session",
        value=new_session,
        httponly=True,
        samesite="lax",
        max_age=60 * 60 * 24 * 7,
    )
    return {"ok": True, "message": msg, "username": username, "session_token": new_session}


@app.post("/api/auth/logout")
def logout(response: Response) -> dict[str, Any]:
    response.delete_cookie("vault_session")
    response.delete_cookie("vault_token")
    return {"ok": True}


@app.get("/api/auth/check")
def auth_check(username: str = Depends(require_user)) -> dict[str, Any]:
    return {
        "ok": True,
        "username": username,
        "model": DEEPSEEK_MODEL,
        "domains": DOMAIN_LABELS,
        "categories": CATEGORY_LABELS,
        "notice_types": NOTICE_TYPE_LABELS,
        "intents": INTENT_LABELS,
        "sources": SOURCE_LABELS,
    }


@app.get("/api/settings/classification-rules")
def api_get_classification_rules(_: str = Depends(require_user)) -> dict[str, Any]:
    return {"rules": get_ai_classification_rules()}


@app.put("/api/settings/classification-rules")
async def api_set_classification_rules(request: Request, _: str = Depends(require_user)) -> dict[str, Any]:
    try:
        body = await request.json()
    except Exception as exc:
        raise HTTPException(status_code=400, detail="无效请求") from exc
    rules = set_ai_classification_rules(str(body.get("rules") or ""))
    return {"ok": True, "rules": rules}


@app.get("/api/entities")
def api_list_entities(
    limit: int = Query(default=100, ge=1, le=300),
    _: str = Depends(require_user),
) -> dict[str, Any]:
    ents = list_active_entities(limit=limit)
    return {"total": len(ents), "entities": ents}


@app.post("/api/entities/merge")
async def api_merge_entities(request: Request, _: str = Depends(require_user)) -> dict[str, Any]:
    try:
        body = await request.json()
    except Exception as exc:
        raise HTTPException(status_code=400, detail="无效请求") from exc
    src_id = str(body.get("source_id") or "").strip()
    tgt_id = str(body.get("target_id") or "").strip()
    merged = merge_entities(src_id, tgt_id)
    if not merged:
        raise HTTPException(status_code=400, detail="合并失败：请检查实体 ID 是否有效且不相同")
    return {"ok": True, "entity": merged}


@app.post("/api/entities/{entity_id}/pin")
async def api_pin_entity(entity_id: str, request: Request, _: str = Depends(require_user)) -> dict[str, Any]:
    try:
        body = await request.json()
    except Exception:
        body = {}
    pinned = bool(body.get("pinned", True))
    ent = set_entity_pinned(entity_id, pinned)
    if not ent:
        raise HTTPException(status_code=404, detail="实体不存在")
    return {"ok": True, "entity": ent}


@app.post("/api/entities/cleanup")
def api_cleanup_entities(_: str = Depends(require_user)) -> dict[str, Any]:
    removed = cleanup_expired_entities()
    return {"ok": True, "removed": removed}


@app.post("/api/entities/bootstrap")
def api_bootstrap_entities(_: str = Depends(require_user)) -> dict[str, Any]:
    return {"ok": True, **bootstrap_entities_from_items()}


@app.post("/api/items/reclassify")
async def api_reclassify_items(request: Request, _: str = Depends(require_user)) -> dict[str, Any]:
    try:
        body = await request.json()
    except Exception:
        body = {}
    if not isinstance(body, dict):
        body = {}
    item_ids = body.get("item_ids") if isinstance(body.get("item_ids"), list) else None
    limit = int(body.get("limit") or 60)
    custom_rules = get_ai_classification_rules()
    targets = list_items_for_reclassify(item_ids=item_ids, limit=limit)
    if not targets:
        return {"ok": True, "total": 0, "updated": 0, "failed": 0}

    async def _reclassify_one(it: dict[str, Any]) -> bool:
        async with _EXTRACT_SEM:
            try:
                img_bytes = None
                img_mime = "image/jpeg"
                if it.get("image_path"):
                    p = Path(it["image_path"])
                    if p.exists():
                        img_bytes = p.read_bytes()
                        img_mime = mimetypes.guess_type(str(p))[0] or "image/jpeg"
                extracted, tokens = await extract_key_info(
                    source=it.get("source") or "other",
                    content=it.get("raw_content") or it.get("summary") or it.get("title") or "",
                    app_name=it.get("app_name") or "",
                    sender=it.get("sender") or "",
                    input_title=it.get("input_title") or "",
                    received_at=it.get("received_at") or "",
                    image_bytes=img_bytes,
                    image_mime=img_mime,
                    custom_rules=custom_rules,
                    known_entities=format_entities_for_prompt(),
                )
                finalize_item_extraction(
                    it["id"],
                    extracted=extracted,
                    app_name=it.get("app_name") or extracted.get("source_app") or "",
                    project_name=it.get("project_name") or extracted.get("project_name") or "",
                    sender=it.get("sender") or extracted.get("sender") or "",
                    model=DEEPSEEK_MODEL,
                    tokens_used=tokens,
                )
                return True
            except Exception as exc:
                logger.warning("reclassify failed for %s: %s", it.get("id"), exc)
                return False

    results = await asyncio.gather(*(_reclassify_one(it) for it in targets))
    updated = sum(1 for ok in results if ok)
    return {"ok": True, "total": len(targets), "updated": updated, "failed": len(targets) - updated}


@app.get("/api/config/ingest-info")
def ingest_info(request: Request, _: str = Depends(require_user)) -> dict[str, Any]:
    base = str(request.base_url).rstrip("/")
    token_configured = bool(VAULT_TOKEN)
    token_hint = f"{VAULT_TOKEN[:4]}…{VAULT_TOKEN[-4:]}" if len(VAULT_TOKEN) >= 10 else ("已配置" if token_configured else "未配置")
    placeholder = "YOUR_VAULT_TOKEN"
    return {
        "base_url": base,
        "token_configured": token_configured,
        "token_hint": token_hint,
        "endpoints": {
            "ios_sms": f"{base}/api/ingest?source=message&token={placeholder}",
            "ios_email": f"{base}/api/ingest?source=email&token={placeholder}",
            "mac_notification": f"{base}/api/ingest?source=mac_notification&token={placeholder}",
            "android_smsforwarder": f"{base}/api/ingest?source=notification&token={placeholder}",
        },
        "sample_json": {
            "content": "[通知正文 / 短信内容]",
            "app": "[App 名称，可选]",
            "sender": "[发件人，可选]",
        },
    }


def _decode_base64_image(raw_b64: str) -> tuple[bytes, str, str]:
    mime = "image/jpeg"
    ext = ".jpg"
    data_str = raw_b64.strip()
    if data_str.startswith("data:") and "," in data_str:
        header, data_str = data_str.split(",", 1)
        if ";" in header:
            mime = header[5:].split(";", 1)[0].strip() or mime
    img_bytes = base64.b64decode(data_str)
    if len(img_bytes) > MAX_IMAGE_BYTES:
        raise HTTPException(status_code=413, detail="图片大小超过 10MB 限制")
    guessed = mimetypes.guess_extension(mime)
    if guessed:
        ext = guessed
    return img_bytes, mime, ext


async def _run_background_extraction(
    *,
    item_id: str,
    source: str,
    app_name: str,
    project_name: str,
    sender: str,
    input_title: str,
    content: str,
    received_at: str,
    image_bytes: bytes | None,
    image_mime: str,
) -> None:
    async with _EXTRACT_SEM:
        try:
            extracted, tokens = await extract_key_info(
                source=source,
                content=content,
                app_name=app_name,
                sender=sender,
                input_title=input_title,
                received_at=received_at,
                image_bytes=image_bytes,
                image_mime=image_mime,
                custom_rules=get_ai_classification_rules(),
                known_entities=format_entities_for_prompt(),
            )
            finalize_item_extraction(
                item_id,
                extracted=extracted,
                app_name=app_name or extracted.get("source_app") or "",
                project_name=project_name or extracted.get("project_name") or "",
                sender=sender or extracted.get("sender") or "",
                model=DEEPSEEK_MODEL,
                tokens_used=tokens,
            )
        except Exception as exc:
            logger.exception("background extraction failed for %s: %s", item_id, exc)
            fail_item_extraction(item_id, str(exc))


async def _process_one(
    *,
    source: str,
    app_name: str = "",
    project_name: str = "",
    sender: str = "",
    input_title: str,
    content: str,
    received_at: str,
    image_bytes: bytes | None = None,
    image_mime: str = "image/jpeg",
    image_ext: str = ".jpg",
    force: bool = False,
    async_mode: bool = True,
) -> dict[str, Any]:
    source = (source or "message").strip().lower()
    if source not in SOURCE_LABELS:
        source = "other"
    app_name = (app_name or "").strip()
    project_name = (project_name or "").strip()
    sender = (sender or "").strip()
    input_title = (input_title or "").strip()
    content = (content or "").strip()
    received_at = (received_at or "").strip()

    if not content and not image_bytes:
        logger.warning("ingest empty payload: source=%s sender=%r title=%r", source, sender, input_title)
        raise HTTPException(status_code=400, detail="content 和 image 不能同时为空")

    content_hash = compute_content_hash(
        source=source,
        sender=sender,
        input_title=input_title,
        content=content,
        image_bytes=image_bytes,
    )

    lock = _INFLIGHT_LOCKS.setdefault(content_hash, asyncio.Lock())
    async with lock:
        if not force:
            existing = find_by_hash(content_hash)
            if existing:
                return {"status": "duplicate", "item": existing}
            if not image_bytes:
                recent_dup = find_recent_duplicate(
                    content=content,
                    input_title=input_title,
                    within_minutes=20,
                )
                if recent_dup:
                    return {"status": "duplicate", "item": recent_dup}

        save_hash = content_hash
        if force:
            save_hash = compute_content_hash(
                source=source,
                sender=sender,
                input_title=f"{input_title}#{datetime.now(LOCAL_TZ).isoformat()}",
                content=content,
                image_bytes=image_bytes,
            )

        if async_mode:
            pending = create_pending_item(
                content_hash=save_hash,
                source=source,
                app_name=app_name,
                project_name=project_name,
                sender=sender,
                input_title=input_title,
                raw_content=content,
                received_at=received_at,
                model=DEEPSEEK_MODEL,
                image_bytes=image_bytes,
                image_ext=image_ext,
            )
            task = asyncio.create_task(
                _run_background_extraction(
                    item_id=pending["id"],
                    source=source,
                    app_name=app_name,
                    project_name=project_name,
                    sender=sender,
                    input_title=input_title,
                    content=content,
                    received_at=received_at,
                    image_bytes=image_bytes,
                    image_mime=image_mime,
                )
            )
            _track_task(task)
            return {"status": "queued", "item": pending}

        extracted, tokens = await extract_key_info(
            source=source,
            content=content,
            app_name=app_name,
            sender=sender,
            input_title=input_title,
            received_at=received_at,
            image_bytes=image_bytes,
            image_mime=image_mime,
            custom_rules=get_ai_classification_rules(),
            known_entities=format_entities_for_prompt(),
        )
        final_app = app_name or extracted.get("source_app") or ""
        final_project = project_name or extracted.get("project_name") or ""
        final_sender = sender or extracted.get("sender") or ""
        item = save_item(
            content_hash=save_hash,
            source=source,
            app_name=final_app,
            project_name=final_project,
            sender=final_sender,
            input_title=input_title,
            raw_content=content,
            received_at=received_at,
            extracted=extracted,
            model=DEEPSEEK_MODEL,
            tokens_used=tokens,
            image_bytes=image_bytes,
            image_ext=image_ext,
        )
        return {"status": "created", "item": item}


def _parse_async_flag(raw_async: Any, raw_sync: Any) -> bool:
    if str(raw_sync or "").strip().lower() in ("1", "true", "yes"):
        return False
    if raw_async is None or str(raw_async).strip() == "":
        return True  # Default fast async ingest so Shortcuts / Share Extension never time out
    return str(raw_async).strip().lower() not in ("0", "false", "no")


@app.post("/api/ingest")
async def ingest(request: Request, _: str = Depends(require_ingest_auth)) -> dict[str, Any]:
    ct = (request.headers.get("content-type") or "").lower()
    image_bytes: bytes | None = None
    image_mime = "image/jpeg"
    image_ext = ".jpg"

    if ct.startswith("multipart/form-data"):
        form = await request.form()
        q = request.query_params
        source = str(form.get("source") or q.get("source") or "message")
        app_name = str(form.get("app") or form.get("app_name") or form.get("source_app") or q.get("app") or q.get("app_name") or "")
        project_name = str(form.get("project") or form.get("project_name") or q.get("project") or q.get("project_name") or "")
        sender = str(form.get("sender") or q.get("sender") or "")
        input_title = str(form.get("title") or q.get("title") or "")
        content = str(form.get("content") or form.get("text") or "")
        received_at = str(form.get("received_at") or q.get("received_at") or "")
        force = str(form.get("force") or q.get("force") or "").lower() in ("1", "true", "yes")
        async_mode = _parse_async_flag(form.get("async") or q.get("async"), form.get("sync") or q.get("sync"))
        upload = form.get("image")
        if not content and upload is None:
            for k, v in form.multi_items():
                if hasattr(v, "read"):
                    raw_part = await v.read()
                    if raw_part:
                        ctype = (getattr(v, "content_type", "") or "").lower()
                        if ctype.startswith("image/"):
                            upload = v
                            image_bytes = raw_part
                            image_mime = ctype
                        else:
                            content = raw_part.decode("utf-8", errors="replace").strip()
                            break
                elif str(v).strip() and k not in ("source", "sender", "title", "received_at", "force", "token", "async", "sync"):
                    content = str(v).strip()
                    break
        if upload is not None and hasattr(upload, "read"):
            raw_bytes = await upload.read()
            if raw_bytes:
                if len(raw_bytes) > MAX_IMAGE_BYTES:
                    raise HTTPException(status_code=413, detail="图片大小超过 10MB 限制")
                image_bytes = raw_bytes
                image_mime = getattr(upload, "content_type", None) or "image/jpeg"
                fname = getattr(upload, "filename", "") or ""
                suffix = Path(fname).suffix.lower()
                if suffix in (".jpg", ".jpeg", ".png", ".webp", ".heic", ".gif"):
                    image_ext = suffix
                if source == "message" and not content:
                    source = "screenshot"
    else:
        raw_bytes = await request.body()
        raw_str = raw_bytes.decode("utf-8", errors="replace").strip()
        q = request.query_params
        parsed_json = None
        if "json" in ct or (raw_str.startswith("{") and raw_str.endswith("}")):
            try:
                obj = json.loads(raw_str)
                if isinstance(obj, dict):
                    parsed_json = obj
            except Exception:
                parsed_json = None

        if parsed_json is not None:
            source = str(parsed_json.get("source") or q.get("source") or "message")
            app_name = str(parsed_json.get("app") or parsed_json.get("app_name") or parsed_json.get("source_app") or q.get("app") or q.get("app_name") or "")
            project_name = str(parsed_json.get("project") or parsed_json.get("project_name") or q.get("project") or q.get("project_name") or "")
            sender = str(parsed_json.get("sender") or q.get("sender") or "")
            input_title = str(parsed_json.get("title") or q.get("title") or "")
            content = str(parsed_json.get("content") or parsed_json.get("text") or parsed_json.get("body") or "")
            received_at = str(parsed_json.get("received_at") or q.get("received_at") or "")
            force = bool(parsed_json.get("force", False))
            async_mode = _parse_async_flag(
                parsed_json.get("async", parsed_json.get("async_mode", q.get("async"))),
                parsed_json.get("sync", q.get("sync")),
            )
            img_b64 = parsed_json.get("image_base64")
            if img_b64:
                image_bytes, image_mime, image_ext = _decode_base64_image(str(img_b64))
                if source == "message" and not content:
                    source = "screenshot"
        else:
            source = str(q.get("source") or "message")
            app_name = str(q.get("app") or q.get("app_name") or q.get("source_app") or "")
            project_name = str(q.get("project") or q.get("project_name") or "")
            sender = str(q.get("sender") or "")
            input_title = str(q.get("title") or "")
            content = raw_str
            received_at = str(q.get("received_at") or "")
            force = str(q.get("force") or "").lower() in ("1", "true", "yes")
            async_mode = _parse_async_flag(q.get("async"), q.get("sync"))

    return await _process_one(
        source=source,
        app_name=app_name,
        project_name=project_name,
        sender=sender,
        input_title=input_title,
        content=content,
        received_at=received_at,
        image_bytes=image_bytes,
        image_mime=image_mime,
        image_ext=image_ext,
        force=force,
        async_mode=async_mode,
    )


@app.post("/api/ingest/test")
async def ingest_test(_: str = Depends(require_user)) -> dict[str, Any]:
    """Send a synthetic sample notification without requiring an LLM API key so onboarding can be verified."""
    now_str = datetime.now(LOCAL_TZ).strftime("%Y-%m-%d %H:%M")
    content = (
        f"【菜鸟驿站】您的顺丰包裹已到小区东门驿站，请凭取件码 8-3-4029 在今日 21:00 前取件。"
        f"测试时间：{now_str}"
    )
    extracted = {
        "title": "菜鸟驿站快递待取（测试）",
        "summary": "顺丰包裹已到达小区东门菜鸟驿站，请在今日 21:00 前凭取件码领取。",
        "source_app": "菜鸟驿站",
        "sender": "菜鸟驿站",
        "project_name": "",
        "category": "order",
        "importance": "high",
        "is_noise": False,
        "key_points": ["快递公司：顺丰", "取件码：8-3-4029", "取件地点：小区东门菜鸟驿站"],
        "action_items": ["今日 21:00 前凭取件码 8-3-4029 取件"],
        "entities": {
            "dates": [f"{datetime.now(LOCAL_TZ).strftime('%Y-%m-%d')} 21:00"],
            "amounts": [],
            "people": ["菜鸟驿站", "顺丰"],
            "locations": ["小区东门菜鸟驿站"],
            "codes": ["8-3-4029"],
            "links": [],
        },
        "tags": ["测试通知", "快递", "取件码"],
    }
    save_hash = compute_content_hash(
        source="notification",
        sender="菜鸟驿站",
        input_title=f"test#{datetime.now(LOCAL_TZ).isoformat()}",
        content=content,
    )
    item = save_item(
        content_hash=save_hash,
        source="notification",
        app_name="菜鸟驿站",
        project_name="",
        sender="菜鸟驿站",
        input_title="测试推送通知",
        raw_content=content,
        received_at=now_str,
        extracted=extracted,
        model="local-test",
        tokens_used=0,
    )
    return {"status": "created", "item": item}


@app.post("/api/ingest/batch")
async def ingest_batch(request: Request, _: str = Depends(require_ingest_auth)) -> dict[str, Any]:
    body = await request.json()
    raw_items = body.get("items") if isinstance(body, dict) else None
    if not isinstance(raw_items, list) or not raw_items:
        raise HTTPException(status_code=400, detail="items 必须为非空数组")
    if len(raw_items) > 50:
        raise HTTPException(status_code=400, detail="单次批量导入最多 50 条")

    async_mode = _parse_async_flag(body.get("async", body.get("async_mode")), body.get("sync"))
    sem = asyncio.Semaphore(3)

    async def _run(entry: Any) -> dict[str, Any]:
        if not isinstance(entry, dict):
            return {"status": "error", "error": "条目格式无效"}
        async with sem:
            try:
                img_bytes = None
                img_mime = "image/jpeg"
                img_ext = ".jpg"
                if entry.get("image_base64"):
                    img_bytes, img_mime, img_ext = _decode_base64_image(str(entry["image_base64"]))
                return await _process_one(
                    source=str(entry.get("source") or "note"),
                    app_name=str(entry.get("app") or entry.get("app_name") or ""),
                    project_name=str(entry.get("project") or entry.get("project_name") or ""),
                    sender=str(entry.get("sender") or ""),
                    input_title=str(entry.get("title") or ""),
                    content=str(entry.get("content") or entry.get("text") or ""),
                    received_at=str(entry.get("received_at") or ""),
                    image_bytes=img_bytes,
                    image_mime=img_mime,
                    image_ext=img_ext,
                    force=bool(entry.get("force", False)),
                    async_mode=async_mode,
                )
            except Exception as exc:
                return {"status": "error", "error": str(exc)}

    results = await asyncio.gather(*(_run(x) for x in raw_items))
    created = sum(1 for r in results if r.get("status") in ("created", "queued"))
    duplicates = sum(1 for r in results if r.get("status") == "duplicate")
    errors = sum(1 for r in results if r.get("status") == "error")
    return {
        "total": len(results),
        "created": created,
        "duplicates": duplicates,
        "errors": errors,
        "results": results,
    }


@app.get("/api/groups")
def list_groups(
    q: str = Query(default=""),
    domain: str = Query(default=""),
    category: str = Query(default=""),
    notice_type: str = Query(default=""),
    intent: str = Query(default=""),
    source: str = Query(default=""),
    importance: str = Query(default=""),
    app_name: str = Query(default=""),
    day: str = Query(default=""),
    date_from: str = Query(default=""),
    date_to: str = Query(default=""),
    include_noise: bool = Query(default=False),
    read_status: str = Query(default=""),
    status: str = Query(default=""),
    has_todos: bool = Query(default=False),
    has_codes: bool = Query(default=False),
    _: str = Depends(require_auth),
) -> dict[str, Any]:
    return query_groups(
        q=q.strip(),
        domain=domain.strip().lower(),
        category=category.strip(),
        notice_type=notice_type.strip().lower(),
        intent=intent.strip().lower(),
        source=source.strip(),
        importance=importance.strip(),
        app_name=app_name.strip(),
        day_key=day.strip(),
        date_from=date_from.strip(),
        date_to=date_to.strip(),
        include_noise=include_noise,
        read_status=read_status.strip().lower(),
        status=status.strip().lower(),
        has_todos=has_todos,
        has_codes=has_codes,
    )


@app.get("/api/items")
def list_items(
    q: str = Query(default=""),
    domain: str = Query(default=""),
    category: str = Query(default=""),
    notice_type: str = Query(default=""),
    intent: str = Query(default=""),
    source: str = Query(default=""),
    importance: str = Query(default=""),
    app_name: str = Query(default=""),
    group_key: str = Query(default=""),
    app_group: str = Query(default=""),
    day: str = Query(default=""),
    date_from: str = Query(default=""),
    date_to: str = Query(default=""),
    include_noise: bool = Query(default=False),
    read_status: str = Query(default=""),
    status: str = Query(default=""),
    has_todos: bool = Query(default=False),
    has_codes: bool = Query(default=False),
    limit: int = Query(default=80, ge=1, le=200),
    offset: int = Query(default=0, ge=0),
    _: str = Depends(require_auth),
) -> dict[str, Any]:
    items, total = query_items(
        q=q.strip(),
        domain=domain.strip().lower(),
        category=category.strip(),
        notice_type=notice_type.strip().lower(),
        intent=intent.strip().lower(),
        source=source.strip(),
        importance=importance.strip(),
        app_name=app_name.strip(),
        group_key=group_key.strip(),
        app_group=app_group.strip(),
        day_key=day.strip(),
        date_from=date_from.strip(),
        date_to=date_to.strip(),
        include_noise=include_noise,
        read_status=read_status.strip().lower(),
        status=status.strip().lower(),
        has_todos=has_todos,
        has_codes=has_codes,
        limit=limit,
        offset=offset,
    )
    return {"total": total, "has_more": (offset + len(items)) < total, "items": items}


@app.get("/api/todos")
def list_todos(
    include_completed: bool = Query(default=True),
    limit: int = Query(default=120, ge=1, le=300),
    _: str = Depends(require_auth),
) -> dict[str, Any]:
    todos = query_todos(include_completed=include_completed, limit=limit)
    return {
        "total": len(todos),
        "pending_count": sum(1 for t in todos if not t["completed"]),
        "todos": todos,
    }


@app.get("/api/codes")
def list_codes(
    limit: int = Query(default=80, ge=1, le=200),
    _: str = Depends(require_auth),
) -> dict[str, Any]:
    return query_codes_and_schedules(limit=limit)


@app.get("/api/chat/history")
def api_chat_history(
    group_key: str = Query(default="__ALL__"),
    limit: int = Query(default=60, ge=1, le=200),
    _: str = Depends(require_user),
) -> dict[str, Any]:
    msgs = get_chat_history(group_key=group_key, limit=limit)
    return {"group_key": group_key or "__ALL__", "messages": msgs}


@app.delete("/api/chat/history")
def api_clear_chat_history(
    group_key: str = Query(default="__ALL__"),
    _: str = Depends(require_user),
) -> dict[str, Any]:
    deleted = clear_chat_history(group_key=group_key)
    return {"ok": True, "group_key": group_key or "__ALL__", "deleted": deleted}


def _resolve_chat_context(body: dict[str, Any]) -> tuple[list[dict[str, Any]], int, str, str]:
    flt = body.get("filters") if isinstance(body.get("filters"), dict) else {}
    item_ids = body.get("item_ids") if isinstance(body.get("item_ids"), list) else None
    group_key = str(body.get("group_key") or "").strip()
    group_name = str(body.get("group_name") or "").strip()

    if item_ids:
        items = get_items_by_ids(item_ids)
        total = len(items)
    else:
        items, total = query_items(
            q=str(flt.get("q") or "").strip(),
            category=str(flt.get("category") or "").strip(),
            source=str(flt.get("source") or "").strip(),
            importance=str(flt.get("importance") or "").strip(),
            app_name=str(flt.get("app_name") or "").strip(),
            group_key=group_key if group_key != "__ALL__" else "",
            date_from=str(flt.get("date_from") or "").strip(),
            date_to=str(flt.get("date_to") or "").strip(),
            include_noise=bool(flt.get("include_noise", False)),
            limit=60,
            offset=0,
        )

    desc_parts = []
    if group_name:
        desc_parts.append(f"当前对话项目:{group_name}")
    if flt.get("date_from") or flt.get("date_to"):
        desc_parts.append(f"时间:{flt.get('date_from') or '不限'}~{flt.get('date_to') or '不限'}")
    if flt.get("category"):
        desc_parts.append(f"分类:{CATEGORY_LABELS.get(flt['category'], flt['category'])}")
    if flt.get("source"):
        desc_parts.append(f"渠道:{SOURCE_LABELS.get(flt['source'], flt['source'])}")
    if flt.get("importance"):
        desc_parts.append(f"重要度:{flt['importance']}")
    if flt.get("q"):
        desc_parts.append(f"关键词:{flt['q']}")
    filter_desc = " / ".join(desc_parts) if desc_parts else "全部时间与分类"

    persist_key = group_key or ("__ALL__" if not group_name or "全部汇总" in group_name else group_name)
    return items, total, filter_desc, persist_key


@app.post("/api/chat")
async def api_chat(request: Request, _: str = Depends(require_user)) -> dict[str, Any]:
    try:
        body = await request.json()
    except Exception as exc:
        raise HTTPException(status_code=400, detail="无效请求") from exc
    user_msg = str(body.get("message") or "").strip()
    if not user_msg:
        raise HTTPException(status_code=400, detail="请输入你的要求")

    items, total, filter_desc, persist_key = _resolve_chat_context(body)
    history = body.get("history") if isinstance(body.get("history"), list) else get_chat_history(persist_key, limit=12)

    append_chat_message(persist_key, "user", user_msg)
    reply, tokens = await chat_with_vault(
        user_message=user_msg,
        items=items,
        filter_desc=filter_desc,
        history=history,
    )
    append_chat_message(persist_key, "assistant", reply, tokens_used=tokens)
    return {
        "reply": reply,
        "group_key": persist_key,
        "matched_count": total,
        "used_count": len(items),
        "tokens_used": tokens,
        "time": datetime.now(LOCAL_TZ).strftime("%Y-%m-%d %H:%M:%S"),
    }


@app.post("/api/chat/stream")
async def api_chat_stream(request: Request, _: str = Depends(require_user)) -> StreamingResponse:
    try:
        body = await request.json()
    except Exception as exc:
        raise HTTPException(status_code=400, detail="无效请求") from exc
    user_msg = str(body.get("message") or "").strip()
    if not user_msg:
        raise HTTPException(status_code=400, detail="请输入你的要求")

    items, total, filter_desc, persist_key = _resolve_chat_context(body)
    history = body.get("history") if isinstance(body.get("history"), list) else get_chat_history(persist_key, limit=12)
    append_chat_message(persist_key, "user", user_msg)

    async def _gen():
        meta = {
            "type": "meta",
            "group_key": persist_key,
            "matched_count": total,
            "used_count": len(items),
        }
        yield f"data: {json.dumps(meta, ensure_ascii=False)}\n\n"
        try:
            async for event in stream_chat_with_vault(
                user_message=user_msg,
                items=items,
                filter_desc=filter_desc,
                history=history,
            ):
                if event.get("type") == "done":
                    saved = append_chat_message(
                        persist_key,
                        "assistant",
                        event["reply"],
                        tokens_used=int(event.get("tokens_used") or 0),
                    )
                    event["message_id"] = saved["id"]
                    event["time"] = saved["created_at"]
                yield f"data: {json.dumps(event, ensure_ascii=False)}\n\n"
        except Exception as exc:
            err_text = f"请求失败：{exc}"
            append_chat_message(persist_key, "assistant", err_text)
            yield f"data: {json.dumps({'type': 'error', 'error': str(exc)}, ensure_ascii=False)}\n\n"

    return StreamingResponse(
        _gen(),
        media_type="text/event-stream",
        headers={
            "Cache-Control": "no-cache",
            "Connection": "keep-alive",
            "X-Accel-Buffering": "no",
        },
    )


@app.post("/api/items/mark-read")
async def api_mark_read(request: Request, _: str = Depends(require_user)) -> dict[str, Any]:
    try:
        body = await request.json()
    except Exception as exc:
        raise HTTPException(status_code=400, detail="无效请求") from exc
    is_read = bool(body.get("is_read", True))
    if body.get("all"):
        updated = mark_all_read(is_read=is_read)
        return {"ok": True, "updated": updated, "is_read": is_read}
    if body.get("app_group"):
        updated = mark_app_group_read(str(body["app_group"]), is_read=is_read)
        return {"ok": True, "updated": updated, "is_read": is_read}
    if body.get("group_key"):
        updated = mark_group_read(str(body["group_key"]), is_read=is_read)
        return {"ok": True, "updated": updated, "is_read": is_read}
    item_ids = body.get("item_ids")
    if not isinstance(item_ids, list) or not item_ids:
        raise HTTPException(status_code=400, detail="请提供 item_ids、group_key 或 all=true")
    updated = mark_items_read([str(x) for x in item_ids], is_read=is_read)
    return {"ok": True, "updated": updated, "is_read": is_read}


@app.post("/api/items/mark-handled")
async def api_mark_handled(request: Request, _: str = Depends(require_user)) -> dict[str, Any]:
    try:
        body = await request.json()
    except Exception as exc:
        raise HTTPException(status_code=400, detail="无效请求") from exc
    is_handled = bool(body.get("is_handled", True))
    if body.get("all"):
        cat = str(body.get("category") or "").strip().lower()
        updated = mark_all_handled(category=cat, is_handled=is_handled)
        return {"ok": True, "updated": updated, "is_handled": is_handled}
    item_ids = body.get("item_ids")
    if not isinstance(item_ids, list) or not item_ids:
        raise HTTPException(status_code=400, detail="请提供 item_ids 或 all=true")
    updated = mark_items_handled([str(x) for x in item_ids], is_handled=is_handled)
    return {"ok": True, "updated": updated, "is_handled": is_handled}


@app.post("/api/todos/complete-all")
def api_complete_all_todos(_: str = Depends(require_user)) -> dict[str, Any]:
    completed = complete_all_todos()
    return {"ok": True, "completed": completed}


@app.get("/api/items/{item_id}")
def fetch_item(item_id: str, _: str = Depends(require_auth)) -> dict[str, Any]:
    item = get_item(item_id)
    if not item:
        raise HTTPException(status_code=404, detail="记录不存在")
    return item


@app.patch("/api/items/{item_id}")
async def patch_item(item_id: str, request: Request, _: str = Depends(require_user)) -> dict[str, Any]:
    try:
        body = await request.json()
    except Exception as exc:
        raise HTTPException(status_code=400, detail="无效请求") from exc
    if not isinstance(body, dict):
        raise HTTPException(status_code=400, detail="请求体必须为 JSON 对象")
    updated = update_item(item_id, body)
    if not updated:
        raise HTTPException(status_code=404, detail="记录不存在")
    return {"ok": True, "item": updated}


@app.post("/api/items/{item_id}/retry")
async def retry_item(item_id: str, _: str = Depends(require_user)) -> dict[str, Any]:
    item = get_item(item_id)
    if not item:
        raise HTTPException(status_code=404, detail="记录不存在")
    img_bytes = None
    img_mime = "image/jpeg"
    if item["image_path"] and Path(item["image_path"]).exists():
        img_bytes = Path(item["image_path"]).read_bytes()
        guessed, _ = mimetypes.guess_type(item["image_path"])
        if guessed:
            img_mime = guessed
    task = asyncio.create_task(
        _run_background_extraction(
            item_id=item["id"],
            source=item["source"],
            app_name=item["app_name"],
            project_name=item["project_name"],
            sender=item["sender"],
            input_title=item["input_title"],
            content=item["raw_content"],
            received_at=item["received_at"],
            image_bytes=img_bytes,
            image_mime=img_mime,
        )
    )
    _track_task(task)
    return {"ok": True, "status": "queued", "id": item["id"]}


@app.get("/api/items/{item_id}/image")
def fetch_item_image(item_id: str, _: str = Depends(require_auth)) -> FileResponse:
    item = get_item(item_id)
    if not item or not item.get("image_path"):
        raise HTTPException(status_code=404, detail="该记录无附带图片")
    img_file = Path(item["image_path"])
    if not img_file.exists():
        raise HTTPException(status_code=404, detail="图片文件不存在")
    media_type, _ = mimetypes.guess_type(str(img_file))
    return FileResponse(
        img_file,
        media_type=media_type or "image/jpeg",
        headers={"Cache-Control": "private, max-age=86400"},
    )


@app.delete("/api/items/{item_id}")
def remove_item(item_id: str, _: str = Depends(require_auth)) -> dict[str, Any]:
    ok = delete_item(item_id)
    if not ok:
        raise HTTPException(status_code=404, detail="记录不存在")
    return {"ok": True, "deleted": item_id}


@app.get("/api/stats")
def stats(_: str = Depends(require_auth)) -> dict[str, Any]:
    return get_stats()


@app.get("/api/digest")
def digest(
    date: str = Query(default=""),
    _: str = Depends(require_auth),
) -> PlainTextResponse:
    day_key = date.strip() or datetime.now(LOCAL_TZ).strftime("%Y-%m-%d")
    return PlainTextResponse(read_daily_digest(day_key), media_type="text/markdown; charset=utf-8")


@app.get("/api/categories/{category}")
def category_md(category: str, _: str = Depends(require_auth)) -> PlainTextResponse:
    return PlainTextResponse(read_category_md(category), media_type="text/markdown; charset=utf-8")


# MARK: - Web & PWA Static Assets


@app.get("/manifest.webmanifest")
def manifest() -> FileResponse:
    return FileResponse(
        STATIC_DIR / "manifest.webmanifest",
        media_type="application/manifest+json",
    )


@app.get("/icon.svg")
def pwa_icon_svg() -> Response:
    svg = (
        '<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 192 192">'
        '<rect width="192" height="192" rx="44" fill="#07c160"/>'
        '<text x="96" y="132" text-anchor="middle" fill="#fff" '
        'font-family="-apple-system,BlinkMacSystemFont,sans-serif" font-size="108" font-weight="700">V</text>'
        "</svg>"
    )
    return Response(content=svg, media_type="image/svg+xml")


@app.get("/sw.js")
def service_worker() -> FileResponse:
    return FileResponse(
        STATIC_DIR / "sw.js",
        media_type="application/javascript",
        headers={"Cache-Control": "no-cache", "Service-Worker-Allowed": "/"},
    )


@app.get("/apple-touch-icon.png")
def apple_touch_icon() -> FileResponse:
    return FileResponse(STATIC_DIR / "icons" / "icon-180.png", media_type="image/png")


@app.get("/icons/{filename}")
def pwa_icon_png(filename: str) -> FileResponse:
    allowed = {"icon-180.png", "icon-192.png", "icon-512.png", "favicon.png"}
    if filename not in allowed:
        raise HTTPException(status_code=404, detail="图标不存在")
    return FileResponse(STATIC_DIR / "icons" / filename, media_type="image/png")


@app.get("/")
def index() -> FileResponse:
    return FileResponse(
        STATIC_DIR / "index.html",
        headers={
            "Cache-Control": "no-cache, no-store, must-revalidate",
            "Pragma": "no-cache",
            "Expires": "0",
        },
    )
