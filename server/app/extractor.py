from __future__ import annotations

import asyncio
import base64
import json
import re
from typing import Any, AsyncIterator

import httpx

from .config import DEEPSEEK_API_KEY, DEEPSEEK_BASE_URL, DEEPSEEK_MODEL

VALID_DOMAINS = {"life", "dev", "noise"}
VALID_INTENTS = {"act_now", "fyi", "ignore"}
VALID_NOTICE_TYPES = {
    "pickup",
    "parcel",
    "meeting",
    "travel",
    "bill",
    "chat",
    "otp",
    "ad",
    "dev_decision",
    "dev_progress",
    "system",
    "memo",
}
VALID_CATEGORIES = {
    # Life
    "pickup",
    "delivery",
    "finance",
    "schedule",
    "social",
    "memo",
    # Dev / AI Agent
    "dev_blocked",
    "dev_done",
    "dev_doc",
    # Noise
    "noise",
    # Legacy fallback
    "todo",
    "order",
    "note",
    "contact",
    "verification_or_ad",
    "other",
}
VALID_IMPORTANCE = {"high", "medium", "low"}

SYSTEM_PROMPT = """你是一个严谨、聪明的个人信息分类与提取管家，负责对用户 iPhone / Mac 同步过来的短信、通知、邮件、备忘录、截图与 AI Agent 汇报进行**三轴智能分类**和结构化提炼。

严格规则：
1. 只提取原文/图片中真实存在的信息，绝对不要编造。
2. 全部输出使用简洁自然的简体中文。
3. **第一轴 `domain`（顶级场景域，必须 3 选 1）**：
   - `"life"`：日常生活事务（取件码、快递订单、账单财务、出行日程、真人沟通、个人备忘/资料）。
   - `"dev"`：AI Agent、软件研发、代码仓库、服务器运维、技术审计与技术学习课程（如 Antigravity、Orca、Cursor、Claude、GitHub、终端等产生的通知）。
   - `"noise"`：一次性登录/注册验证码、纯营销推广/广告/福利促销/无意义种草推送。
4. **第二轴 `category`（精准业务子类，必须从以下 10 个枚举中选 1 个）**：
   - 生活域 (`domain="life"`)：
     - `"pickup"`：快递取件码、驿站提货码、丰巢/菜鸟/快递柜取件通知、奶茶/餐厅取餐码、门票/团购核销码。
     - `"delivery"`：不含取件码的快递物流动态（发货/派送/签收）、电商/外卖订单、酒店预订。
     - `"finance"`：消费扣款、入账、转账、银行通知、信用卡还款、缴费、发票、报销。
     - `"schedule"`：会议、预约、截止时间、航班/高铁/车次出行安排。
     - `"social"`：微信/短信/邮件中真人发来的需要回复或保存的重要消息。
     - `"memo"`：个人备忘录、灵感笔记、联系人/地址/名片、截图收藏。
   - 开发域 (`domain="dev"`)：
     - `"dev_blocked"`：AI Agent 或开发任务**卡住等你输入/确认/拍板/审批/报错需处理**（例如「需要输入」「等待确认下一步」「方案决策」「构建失败需介入」）。
     - `"dev_done"`：AI Agent 或开发任务**已完成/已推送/已修复/已部署/已重启**的进度汇报（纯知悉，无需立即操作）。
     - `"dev_doc"`：技术方案定稿、代码审计报告、架构梳理、技术课程/学习资料。
   - 噪音域 (`domain="noise"`)：
     - `"noise"`：一次性验证码、广告营销、福利促销、以及**伪装成好友消息的 App 拟人化营销推送**。
   - **【防误判红线：严防将商业/拟人化推送误判为真人好友 (`social`)】**：
     - 真正的人际消息（`social`）应有明确的真人沟通语境，且来源通常是微信、信息/短信、邮件、飞书、钉钉、企业微信、Slack 等通讯软件；**严禁**将高德地图、百度地图、淘宝、京东、美团、抖音、小红书、携程、滴滴等非通讯类 App 的营销推送归为 `social`！
     - 特别警惕国内 App 常见的「**伪装成好友发消息**」引流套路，以下情况**必须判定为广告噪音**（`domain="noise"`, `category="noise"`, `intent="ignore"`, `is_noise=true`, `importance="low"`, `action_items=[]`）：
       1. **明星/KOL 导航语音包推送**：出现 `[语音包]`（真人微信语音是 `[语音]` 而不是 `[语音包]`！），例如「孙越\n[语音包]」「郭德纲 [语音包]」「林志玲给你发来语音包」等，这是高德/百度地图等导航软件的语音包广告，**不是**用户的真实朋友！
       2. **拟人化诱导点击推送**：如「你的好友给你发了一条消息/红包」「有人@了你，快来看看」「专属客服发来福利」「好友邀请你领券/拆红包」等无实质真人对话内容的泛化诱导通知。
       3. 当 `app_name` 缺失且原文极短、仅包含人名/明星名 + `[语音包]`/`[福利]`/`[红包]` 等营销占位符时，优先识别为营销推送噪音，切勿脑补成「联系人发来消息需要回复」！
       4. **无正文纯号码通知**：原文仅包含一个陌生手机号/电话号码（如 `184 6671 1157`）且无任何消息正文或来电摘要时，判定为噪音（`domain="noise"`, `category="noise"`, `notice_type="system"`, `intent="ignore"`, `is_noise=true`, `importance="low"`）。
       5. **与个人无关的公共资讯/新闻推送**：如远方地震速报（非本地强震预警）、政务/新闻客户端泛化政策新闻推送、娱乐八卦/热搜推送，判定为噪音（`domain="noise"`, `category="noise"`, `notice_type="system"`, `intent="ignore"`, `is_noise=true`, `importance="low"`）。
5. **第三轴 `intent`（行动意图，必须 3 选 1）**：
   - `"act_now"`：需要用户尽快采取行动（如待取快递 `pickup`、AI 等你输入 `dev_blocked`、临近会议/还款、需要回复的真人消息）。
   - `"fyi"`：仅需知悉归档（如开发已完成汇报 `dev_done`、普通消费记录、学习笔记 `dev_doc`）。
   - `"ignore"`：噪音拦截（`is_noise=true`）。
   - 注意：只有真正需要用户后续去做的事项才放入 `action_items`；纯「已完成/已部署」的开发进度通知，`action_items` 应为空数组 `[]`！
   - **每日聊天汇总（`source="chat_digest"`）特别规则**：当输入是微信/企业微信按日聚合的多轮聊天记录时，综合全天上下文提炼核心结论、待办、会议、日程、金额与单号；如果全天只是纯寒暄/表情/「好的」「收到」，则 `intent="fyi"`、`importance="low"`、`action_items=[]`，切勿把闲聊夸大为待办。
6. **实体分离规则**：
   - `entities.pickup_codes`：仅放真正的取件码、取餐码、自提码、核销码（严禁放 git hash、分支名、文件路径、版本号、一次性登录验证码）。
   - `entities.tracking_numbers`：仅放快递运单号、电商订单号、航班号、火车车次、预约号。
   - 不要把 git commit hash、分支名（如 `main`）、文件名（如 `foo.py`）或主机名（如 `ws-200`）放进 `pickup_codes` 或 `tracking_numbers`。
7. 必须仅返回一个合法 JSON 对象，结构如下：
{
  "title": "简短标题（不超过24字）",
  "summary": "1-2句话提炼的核心关键信息",
  "source_app": "来源软件或平台名称（如微信、支付宝、信息、丰巢、Antigravity等；无法判断则空字符串）",
  "sender": "发件人/联系人/发送方机构或号码（如人名、菜鸟驿站、丰巢、10086等；无法判断则空字符串）",
  "canonical_entity": "本条信息对应的核心实体规范名（人名/机构/软件或开发项目，如「富邦华一 李方雨」或「Antigravity · notify-vault」；若下方给出了已知活跃实体且明显是同一人/同一项目，必须严格复用已有规范名，切勿拆成两个名称）",
  "entity_type": "person | org | project | app | other",
  "project_name": "仅当 domain='dev' 时提取具体开发项目或仓库名（如 notify-vault、xinfer、vlike）；生活类软件必须返回空字符串",
  "domain": "life | dev | noise",
  "category": "pickup | delivery | finance | schedule | social | memo | dev_blocked | dev_done | dev_doc | noise",
  "notice_type": "精准通知种类（12选1）：pickup(取件码/取餐码) | parcel(快递物流/订单) | meeting(会议邀请/提醒) | travel(机票/高铁/打车/酒店出行) | bill(账单/扣款/入账/缴费) | chat(真人好友/群聊/邮件消息) | otp(一次性登录/支付验证码) | ad(营销广告/福利/导航语音包等伪装广告) | dev_decision(AI或开发卡住等你决策/输入) | dev_progress(开发任务完成/推送/部署进度) | system(系统/账号安全/App普通状态通知) | memo(个人备忘/技术方案/学习笔记)",
  "intent": "act_now | fyi | ignore",
  "importance": "high | medium | low",
  "is_noise": false,
  "key_points": ["关键事实1"],
  "action_items": ["仅填真正需要用户跟进的行动项，没有则返回空数组"],
  "entities": {
    "pickup_codes": ["仅取件码/取餐码/核销码"],
    "tracking_numbers": ["仅快递单号/订单号/航班号/车次"],
    "dates": ["涉及的具体日期或时间"],
    "amounts": ["涉及金额"],
    "people": ["涉及人名/机构/联系人"],
    "locations": ["涉及地点/快递柜位置/地址"],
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
    category = str(raw.get("category", "memo")).strip().lower()
    if category not in VALID_CATEGORIES:
        category = "memo"

    is_noise = bool(raw.get("is_noise", False))
    if category in ("noise", "verification_or_ad"):
        is_noise = True
        category = "noise"

    domain = str(raw.get("domain", "")).strip().lower()
    if domain not in VALID_DOMAINS:
        if is_noise:
            domain = "noise"
        elif category in ("dev_blocked", "dev_done", "dev_doc"):
            domain = "dev"
        else:
            domain = "life"
    if is_noise:
        domain = "noise"

    intent = str(raw.get("intent", "")).strip().lower()
    if intent not in VALID_INTENTS:
        if is_noise:
            intent = "ignore"
        elif category in ("pickup", "dev_blocked"):
            intent = "act_now"
        else:
            intent = "fyi"
    if is_noise:
        intent = "ignore"

    importance = str(raw.get("importance", "medium")).strip().lower()
    if importance not in VALID_IMPORTANCE:
        importance = "low" if is_noise else "medium"
    if is_noise:
        importance = "low"
    elif category in ("pickup", "dev_blocked") and importance == "low":
        importance = "high"

    title = str(raw.get("title", "")).strip() or fallback_title or "未命名记录"
    if len(title) > 60:
        title = title[:60]

    summary = str(raw.get("summary", "")).strip() or fallback_summary or title

    raw_entities = raw.get("entities") if isinstance(raw.get("entities"), dict) else {}
    pickup_codes = _as_str_list(raw_entities.get("pickup_codes"))
    tracking_numbers = _as_str_list(raw_entities.get("tracking_numbers"))
    merged_codes: list[str] = []
    for c in pickup_codes + tracking_numbers:
        if c not in merged_codes:
            merged_codes.append(c)
    if not merged_codes and domain == "life":
        merged_codes = _as_str_list(raw_entities.get("codes"))

    entities = {
        "pickup_codes": pickup_codes,
        "tracking_numbers": tracking_numbers,
        "dates": _as_str_list(raw_entities.get("dates")),
        "amounts": _as_str_list(raw_entities.get("amounts")),
        "people": _as_str_list(raw_entities.get("people")),
        "locations": _as_str_list(raw_entities.get("locations")),
        "codes": merged_codes,
        "links": _as_str_list(raw_entities.get("links")),
    }

    notice_type = str(raw.get("notice_type", "")).strip().lower()
    if notice_type not in VALID_NOTICE_TYPES:
        fallback_nt = {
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
            "noise": "ad",
        }
        notice_type = fallback_nt.get(category, "system")
    if notice_type in ("otp", "ad"):
        is_noise = True
        domain = "noise"
        category = "noise"
        intent = "ignore"
        importance = "low"

    source_app = str(raw.get("source_app", "")).strip()[:60]
    sender_val = str(raw.get("sender", "")).strip()[:80]
    canonical_entity = str(raw.get("canonical_entity", "")).strip()[:64]
    entity_type = str(raw.get("entity_type", "")).strip().lower()
    if entity_type not in {"person", "org", "project", "app", "other"}:
        entity_type = ""
    project_name = str(raw.get("project_name", "")).strip()[:48]
    return {
        "title": title,
        "summary": summary,
        "source_app": source_app,
        "sender": sender_val,
        "canonical_entity": canonical_entity,
        "entity_type": entity_type,
        "project_name": project_name,
        "domain": domain,
        "category": category,
        "notice_type": notice_type,
        "intent": intent,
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
    custom_rules: str = "",
    known_entities: str = "",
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

    sys_prompt = SYSTEM_PROMPT
    if known_entities and known_entities.strip():
        sys_prompt += (
            "\n\n=== 当前已知活跃实体（若新消息与以下实体为同一人/机构/项目，canonical_entity 必须严格复用已有规范名） ===\n"
            + known_entities.strip()
        )
    if custom_rules and custom_rules.strip():
        sys_prompt += (
            "\n\n=== 用户自定义分类偏好（优先级最高，请严格遵守） ===\n"
            + custom_rules.strip()
        )

    payload = {
        "model": DEEPSEEK_MODEL,
        "messages": [
            {"role": "system", "content": sys_prompt},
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
