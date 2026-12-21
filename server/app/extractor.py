from __future__ import annotations

import asyncio
import base64
import json
import re
from typing import Any, AsyncIterator

import httpx

from .config import DEEPSEEK_API_KEY, DEEPSEEK_BASE_URL, DEEPSEEK_MODEL

VALID_CATEGORIES = {
    "schedule",
    "todo",
    "finance",
    "order",
    "note",
    "contact",
    "verification_or_ad",
    "other",
}
VALID_IMPORTANCE = {"high", "medium", "low"}

SYSTEM_PROMPT = """你是一个严谨的个人信息提取助手，专门从用户 iPhone / Mac 同步过来的短信、iMessage、通知、邮件、备忘录、截图等内容中提炼高价值关键信息，用于归档到个人知识库。

严格规则：
1. 只提取原文/图片中真实存在的信息，绝对不要编造。
2. 全部输出使用简洁自然的简体中文。
3. 准确判断噪音（is_noise）：
   - 一次性登录/注册验证码、纯营销推广/广告/垃圾短信、电商/视频/外卖等 App 的纯促销种草或无实质内容的推荐推送 -> category 设为 "verification_or_ad"，is_noise 设为 true，importance 设为 "low"。
   - 快递取件码、账单扣款、银行入账、机票火车票、会议日程、重要通知、个人备忘录 -> 不是噪音（is_noise 设为 false）！
4. 分类（category）只能从以下 8 个枚举值中选 1 个：
   - "schedule": 日程、会议、预约、时间约定、出行航班/车次时间
   - "todo": 待办任务、需要回复或处理的事项
   - "finance": 账单、消费、转账、银行通知、缴费、发票、报销
   - "order": 快递物流、取件码、电商订单、外卖、酒店预订
   - "note": 备忘录、灵感、笔记、清单、学习或工作资料
   - "contact": 联系人、电话号码、地址、账号、名片
   - "verification_or_ad": 一次性验证码或纯营销广告噪音
   - "other": 其他有保留价值的信息
5. 必须仅返回一个合法 JSON 对象，结构如下：
{
  "title": "简短标题（不超过24字）",
  "summary": "1-2句话提炼的核心关键信息",
  "source_app": "来源软件或平台名称（如微信、支付宝、信息、邮件、淘宝、京东、美团、日历、招商银行等；无法判断则空字符串）",
  "sender": "发件人/联系人/发送方机构或号码（如人名、群名、手机号、菜鸟驿站、10086等；无法判断则空字符串）",
  "project_name": "仅当来源属于 AI Agent 或开发工具（如 Antigravity、Orca、Cursor、Claude、Codex、VS Code、Windsurf、Xcode、GitHub、GitLab、终端等）时，提取具体的开发项目或仓库名称（如 my-app、backend-api、docs-site，尽量统一为简短项目名）；如果是高德地图、微信、淘宝、美团、支付宝、银行、短信等非开发类软件，必须返回空字符串",
  "category": "上述8个枚举之一",
  "importance": "high | medium | low",
  "is_noise": false,
  "key_points": ["关键事实1（如时间、金额、单号、取件码、地址、核心内容）"],
  "action_items": ["需要用户后续跟进的具体行动，没有则返回空数组"],
  "entities": {
    "dates": ["涉及的具体日期或时间"],
    "amounts": ["涉及金额"],
    "people": ["涉及人名/机构/联系人"],
    "locations": ["涉及地点/地址"],
    "codes": ["仅限取件码、取餐码、快递运单号、电商订单号、航班号、火车车次、预约/核销码等生活与业务编号（严禁填入一次性登录验证码、git commit hash、分支名、代码文件路径、版本号或服务器名）"],
    "links": ["URL链接"]
  },
  "tags": ["1到4个简短中文标签"]
}"""


def _strip_code_fences(text: str) -> str:
    cleaned = text.strip()
    if cleaned.startswith("```"):
        cleaned = re.sub(r"^```[a-zA-Z0-9_-]*\s*", "", cleaned)
        cleaned = re.sub(r"\s*```$", "", cleaned)
    return cleaned.strip()


def _as_str_list(value: Any, limit: int = 12) -> list[str]:
    if not isinstance(value, list):
        return []
    out: list[str] = []
    for item in value:
        s = str(item).strip()
        if s and s not in out:
            out.append(s)
        if len(out) >= limit:
            break
    return out


def _normalize_result(raw: dict[str, Any], fallback_title: str, fallback_summary: str) -> dict[str, Any]:
    category = str(raw.get("category", "other")).strip().lower()
    if category not in VALID_CATEGORIES:
        category = "other"

    is_noise = bool(raw.get("is_noise", False))
    if category == "verification_or_ad":
        is_noise = True

    importance = str(raw.get("importance", "medium")).strip().lower()
    if importance not in VALID_IMPORTANCE:
        importance = "low" if is_noise else "medium"
    if is_noise:
        importance = "low"

    title = str(raw.get("title", "")).strip() or fallback_title or "未命名记录"
    if len(title) > 60:
        title = title[:60]

    summary = str(raw.get("summary", "")).strip() or fallback_summary or title

    raw_entities = raw.get("entities") if isinstance(raw.get("entities"), dict) else {}
    entities = {
        "dates": _as_str_list(raw_entities.get("dates")),
        "amounts": _as_str_list(raw_entities.get("amounts")),
        "people": _as_str_list(raw_entities.get("people")),
        "locations": _as_str_list(raw_entities.get("locations")),
        "codes": _as_str_list(raw_entities.get("codes")),
        "links": _as_str_list(raw_entities.get("links")),
    }

    source_app = str(raw.get("source_app", "")).strip()[:60]
    sender_val = str(raw.get("sender", "")).strip()[:80]
    project_name = str(raw.get("project_name", "")).strip()[:48]
    return {
        "title": title,
        "summary": summary,
        "source_app": source_app,
        "sender": sender_val,
        "project_name": project_name,
        "category": category,
        "importance": importance,
        "is_noise": is_noise,
        "key_points": _as_str_list(raw.get("key_points"), limit=15),
        "action_items": _as_str_list(raw.get("action_items"), limit=10),
        "entities": entities,
        "tags": _as_str_list(raw.get("tags"), limit=6),
    }


async def extract_key_info(
    *,
    source: str,
    content: str,
    app_name: str = "",
    sender: str = "",
    input_title: str = "",
    received_at: str = "",
    image_bytes: bytes | None = None,
    image_mime: str = "image/jpeg",
) -> tuple[dict[str, Any], int]:
    if not DEEPSEEK_API_KEY:
        raise RuntimeError("DEEPSEEK_API_KEY is not configured")

    meta_lines = [f"来源类型: {source}"]
    if app_name:
        meta_lines.append(f"来源软件: {app_name}")
    if sender:
        meta_lines.append(f"发件人/来源方: {sender}")
    if input_title:
        meta_lines.append(f"原始标题: {input_title}")
    if received_at:
        meta_lines.append(f"时间: {received_at}")
    if content:
        meta_lines.append(f"正文内容:\n{content}")
    elif image_bytes:
        meta_lines.append("正文内容: （见附带图片/截图，请识别图中文字并提取关键信息）")

    user_text = "\n".join(meta_lines)

    if image_bytes:
        b64 = base64.b64encode(image_bytes).decode("ascii")
        user_content: Any = [
            {"type": "text", "text": user_text},
            {"type": "image_url", "image_url": {"url": f"data:{image_mime};base64,{b64}"}},
        ]
    else:
        user_content = user_text

    payload = {
        "model": DEEPSEEK_MODEL,
        "messages": [
            {"role": "system", "content": SYSTEM_PROMPT},
            {"role": "user", "content": user_content},
        ],
        "response_format": {"type": "json_object"},
        "temperature": 0.1,
        "max_tokens": 2048,
    }

    headers = {
        "Authorization": f"Bearer {DEEPSEEK_API_KEY}",
        "Content-Type": "application/json",
    }

    last_err: Exception | None = None
    data: dict[str, Any] | None = None
    async with httpx.AsyncClient(timeout=90.0) as client:
        for attempt in range(2):
            try:
                resp = await client.post(
                    f"{DEEPSEEK_BASE_URL}/chat/completions",
                    headers=headers,
                    json=payload,
                )
                resp.raise_for_status()
                data = resp.json()
                break
            except Exception as exc:
                last_err = exc
                if attempt == 0:
                    await asyncio.sleep(1.2)
                else:
                    raise RuntimeError(f"DeepSeek API 调用失败: {exc}") from exc

    if not data:
        raise RuntimeError(f"DeepSeek API 返回为空: {last_err}")

    choices = data.get("choices") or []
    msg = choices[0].get("message", {}) if choices else {}
    raw_text = (msg.get("content") or "").strip()
    usage = data.get("usage") or {}
    total_tokens = int(usage.get("total_tokens") or 0)

    fallback_title = input_title or (content[:24] if content else "图片提取记录")
    fallback_summary = content[:140] if content else "图片内容提取"

    try:
        parsed = json.loads(_strip_code_fences(raw_text))
        if not isinstance(parsed, dict):
            parsed = {}
    except Exception:
        parsed = {
            "title": fallback_title,
            "summary": raw_text[:300] if raw_text else fallback_summary,
            "category": "other",
            "importance": "medium",
            "is_noise": False,
        }

    return _normalize_result(parsed, fallback_title, fallback_summary), total_tokens


CHAT_SYSTEM_PROMPT = """你是用户的专属私人信息管家，运行在严格只读模式（不能也不会帮用户发送短信、消息或修改手机数据）。
你会根据用户从 iPhone / Mac 同步到服务器的「关键信息库」记录，准确、简洁、有条理地回应用户的要求（如汇总待办、梳理日程、统计账单、查找单号/取件码、按主题归纳、排优先级等）。
规则：
1. 严格基于提供的记录作答，绝不编造不存在的通知、金额、时间或联系人。
2. 如果当前筛选范围内没有相关记录，直接如实说明，并提示用户可放宽时间或分类筛选条件。
3. 使用清晰的简体中文 Markdown 排版（支持标题、加粗、无序列表、待办列表），直接给结论，不啰嗦。"""


def _build_chat_messages(
    *,
    user_message: str,
    items: list[dict[str, Any]],
    filter_desc: str = "",
    history: list[dict[str, str]] | None = None,
) -> list[dict[str, str]]:
    lines = [f"当前筛选范围：{filter_desc or '全部记录'}（共 {len(items)} 条）"]
    if not items:
        lines.append("（当前筛选条件下暂无记录）")
    else:
        for idx, it in enumerate(items[:60], 1):
            meta = [it.get("created_at", ""), it.get("source_label", "")]
            if it.get("app_name"):
                meta.append(f"软件:{it['app_name']}")
            if it.get("sender"):
                meta.append(f"发件人:{it['sender']}")
            meta.append(f"分类:{it.get('category_label', it.get('category', ''))}")
            meta.append(f"重要度:{it.get('importance', '')}")
            lines.append(f"[{idx}] {' | '.join(m for m in meta if m)}")
            lines.append(f"  标题: {it.get('title', '')}")
            lines.append(f"  摘要: {it.get('summary', '')}")
            kps = it.get("key_points") or []
            if kps:
                lines.append("  要点: " + "；".join(str(x) for x in kps[:8]))
            acts = it.get("action_items") or []
            done_set = set(it.get("completed_actions") or [])
            if acts:
                formatted_acts = [f"{'[已完成]' if a in done_set else '[待办]'}{a}" for a in acts[:6]]
                lines.append("  待办: " + "；".join(formatted_acts))
            ent = it.get("entities") or {}
            ent_bits = []
            for k, lbl in [
                ("dates", "时间"),
                ("amounts", "金额"),
                ("people", "人物"),
                ("locations", "地点"),
                ("codes", "编码/单号"),
            ]:
                vs = ent.get(k) or []
                if vs:
                    ent_bits.append(f"{lbl}:{','.join(str(v) for v in vs[:5])}")
            if ent_bits:
                lines.append("  实体: " + " | ".join(ent_bits))

    context_block = "\n".join(lines)
    messages: list[dict[str, str]] = [
        {"role": "system", "content": CHAT_SYSTEM_PROMPT + "\n\n=== 用户关键信息库上下文 ===\n" + context_block}
    ]
    for h in (history or [])[-8:]:
        role = h.get("role")
        txt = str(h.get("content") or "").strip()
        if role in ("user", "assistant") and txt:
            messages.append({"role": role, "content": txt[:1500]})
    messages.append({"role": "user", "content": user_message.strip()})
    return messages


async def chat_with_vault(
    *,
    user_message: str,
    items: list[dict[str, Any]],
    filter_desc: str = "",
    history: list[dict[str, str]] | None = None,
) -> tuple[str, int]:
    if not DEEPSEEK_API_KEY:
        raise RuntimeError("DEEPSEEK_API_KEY is not configured")

    messages = _build_chat_messages(
        user_message=user_message,
        items=items,
        filter_desc=filter_desc,
        history=history,
    )
    payload = {
        "model": DEEPSEEK_MODEL,
        "messages": messages,
        "temperature": 0.2,
        "max_tokens": 2048,
    }
    headers = {
        "Authorization": f"Bearer {DEEPSEEK_API_KEY}",
        "Content-Type": "application/json",
    }
    async with httpx.AsyncClient(timeout=90.0) as client:
        resp = await client.post(f"{DEEPSEEK_BASE_URL}/chat/completions", headers=headers, json=payload)
        resp.raise_for_status()
        data = resp.json()
    choices = data.get("choices") or []
    reply = ((choices[0].get("message") or {}).get("content") or "").strip() if choices else ""
    tokens = int((data.get("usage") or {}).get("total_tokens") or 0)
    return reply or "（模型未返回内容，请重试）", tokens


async def stream_chat_with_vault(
    *,
    user_message: str,
    items: list[dict[str, Any]],
    filter_desc: str = "",
    history: list[dict[str, str]] | None = None,
) -> AsyncIterator[dict[str, Any]]:
    """Yield {'type':'delta','content':...} chunks followed by {'type':'done','reply':...,'tokens_used':...}."""
    if not DEEPSEEK_API_KEY:
        raise RuntimeError("DEEPSEEK_API_KEY is not configured")

    messages = _build_chat_messages(
        user_message=user_message,
        items=items,
        filter_desc=filter_desc,
        history=history,
    )
    payload = {
        "model": DEEPSEEK_MODEL,
        "messages": messages,
        "temperature": 0.2,
        "max_tokens": 2048,
        "stream": True,
    }
    headers = {
        "Authorization": f"Bearer {DEEPSEEK_API_KEY}",
        "Content-Type": "application/json",
    }

    full_parts: list[str] = []
    tokens_used = 0
    async with httpx.AsyncClient(timeout=120.0) as client:
        async with client.stream(
            "POST",
            f"{DEEPSEEK_BASE_URL}/chat/completions",
            headers=headers,
            json=payload,
        ) as resp:
            resp.raise_for_status()
            ctype = (resp.headers.get("content-type") or "").lower()
            if "application/json" in ctype:
                data = json.loads(await resp.aread())
                choices = data.get("choices") or []
                reply = ((choices[0].get("message") or {}).get("content") or "").strip() if choices else ""
                tokens_used = int((data.get("usage") or {}).get("total_tokens") or 0)
                if reply:
                    yield {"type": "delta", "content": reply}
                yield {"type": "done", "reply": reply or "（模型未返回内容，请重试）", "tokens_used": tokens_used}
                return

            async for raw_line in resp.aiter_lines():
                line = raw_line.strip()
                if not line or not line.startswith("data:"):
                    continue
                data_str = line[5:].strip()
                if data_str == "[DONE]":
                    break
                try:
                    chunk = json.loads(data_str)
                except Exception:
                    continue
                usage = chunk.get("usage")
                if isinstance(usage, dict) and usage.get("total_tokens"):
                    tokens_used = int(usage["total_tokens"])
                choices = chunk.get("choices") or []
                if not choices:
                    continue
                delta = choices[0].get("delta") or {}
                piece = delta.get("content")
                if piece:
                    full_parts.append(piece)
                    yield {"type": "delta", "content": piece}

    final_reply = "".join(full_parts).strip() or "（模型未返回内容，请重试）"
    yield {"type": "done", "reply": final_reply, "tokens_used": tokens_used}
