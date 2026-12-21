# Notify Vault（关键信息提取库）

一个严格只读的个人通知与关键信息归档系统：通过 **iPhone / macOS 原生「快捷指令」自动化** 实时采集短信、App 通知、邮件、备忘录与截图，由大模型自动去噪、提取关键实体与待办、按 Markdown 与 SQLite 双轨归档，并提供 **微信桌面端风格 Web / 原生 macOS 客户端**，支持按项目/软件分会话浏览、已读未读管理，以及随时向 AI 提问。

> **安全边界**：本服务仅做单向采集与只读提取，不具备向手机或第三方发送消息的能力。

---

## 核心特性

- **多端原生无侵入采集**：通过 iOS / macOS 系统自带「快捷指令」自动化触发，无需越狱、无需授予终端完全磁盘访问权限。
- **AI 自动提炼与去噪**：
  - 自动识别 **来源软件**、**发件人/机构**、**时间、金额、地点、单号/取件码、链接** 及 **待办事项**；
  - 自动过滤一次性验证码与纯营销广告推送（可按需勾选查看）；
  - 并发去重锁，避免同一条通知多次触发重复调用模型。
- **微信风格「一项目一会话」界面**：
  - 普通日常软件（如高德地图、微信、银行等）自动归入同一会话；
  - **AI Agent / 开发工具**（如 Antigravity、Orca、Cursor、Claude、VS Code、GitHub 等）自动识别 `project_name`，按 `软件 · 项目名` 拆分为独立会话；
  - 支持在每个会话内直接向 AI 提要求（总结重点、提取待办、统计账单等），且保留完整未整理原始记录视图。
- **已读 / 未读机制**：红点未读角标、点进会话自动已读、单条切换已读/未读、15 秒静默拉新。
- **安全认证**：
  - Web 与客户端使用账号密码登录，密码采用 **`scrypt` + 16 字节随机盐** 单向不可逆哈希存储（永不存明文、不可解密），内置防爆破限流；
  - 快捷指令写入使用独立 `VAULT_TOKEN`，严格限制为**仅可写入、不可读取**历史记录。
- **双轨持久化**：SQLite（检索与状态管理）+ Markdown（每日汇总 `daily/YYYY-MM-DD.md`、分类归档 `categories/*.md`、单条笔记 `items/*.md`）。
- **轻量原生 macOS 客户端**：基于 Swift + WebKit 编译，仅 ~80 KB，支持记住登录状态、快捷键与截图上传。

---

## 目录结构

```text
notify-vault/
├── server/
│   ├── app/
│   │   ├── main.py          # FastAPI 接口与鉴权
│   │   ├── auth.py          # scrypt 不可逆密码与会话签发
│   │   ├── extractor.py     # LLM 结构化提取与只读对话
│   │   ├── storage.py       # SQLite + Markdown 双轨归档
│   │   ├── config.py        # 环境变量配置
│   │   └── static/
│   │       └── index.html   # 微信风格前端单页应用
│   ├── requirements.txt
│   └── .env.example
├── client-macos/
│   ├── main.swift           # 原生 macOS WebKit 客户端
│   ├── Info.plist
│   └── build.sh             # 一键编译安装脚本
├── deploy/
│   └── notify-vault.service.example
├── .gitignore
└── LICENSE
```

---

## 快速开始

### 1. 部署服务端

```bash
cd server
python3 -m venv .venv
source .venv/bin/activate
pip install -r requirements.txt

cp .env.example .env
# 编辑 .env，填入你的 DEEPSEEK_API_KEY、随机 VAULT_TOKEN 和初始账号密码
```

启动服务：

```bash
uvicorn app.main:app --host 0.0.0.0 --port 8000
```

如需以 systemd 常驻运行，可参考 [deploy/notify-vault.service.example](deploy/notify-vault.service.example)。

### 2. 配置 iPhone / Mac 快捷指令自动化

在 iPhone 或 Mac 的 **「快捷指令」App → 自动化 → `+` → 收到通知时**（选择需要同步的 App，设为「立即运行」），添加操作 **「获取 URL 内容」**：

- **URL**：
  - iPhone 通知：`https://YOUR_SERVER_DOMAIN/api/ingest?source=notification&token=YOUR_VAULT_TOKEN`
  - Mac 通知：`https://YOUR_SERVER_DOMAIN/api/ingest?source=mac_notification&token=YOUR_VAULT_TOKEN`
  - 短信/备忘录：将 `source` 改为 `message` 或 `note`
- **方法**：`POST`
- **请求体**：`JSON`
  - `content`：选择触发器传入的 **通知正文** 变量
  - `app`（可选）：通知的 **App 名称**
  - `sender`（可选）：通知的 **标题 / 发件人**

> 生产环境强烈建议配合 Nginx / Caddy 反向代理启用 HTTPS。

### 3. 编译安装 macOS 原生客户端（可选）

```bash
cd client-macos
SERVER_URL="https://YOUR_SERVER_DOMAIN/" ./build.sh
```

编译完成后会安装到 `/Applications/VaultClient.app`，可直接在 Spotlight 中打开。

---

## 开源与安全说明

- 仓库内不包含任何真实服务器地址、API Key、访问令牌或个人数据；
- 首次启动后请立即登录修改默认密码；
- 切勿将 `.env` 与 `data/` 目录提交到版本控制中（已在 `.gitignore` 中排除）。

## License

[MIT](LICENSE)
