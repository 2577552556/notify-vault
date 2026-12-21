# Notify Vault（关键信息提取库 v2）

一个严格只读的个人通知与关键信息 AI 归档系统：通过 **iOS 原生 App（AppIntent / Share Extension / Widget）**、**macOS 菜单栏客户端（本地监听系统通知中心）** 与 **Webhook** 实时采集短信、通知、邮件、备忘录与截图，由大模型在后台异步去噪、提炼待办/取件码/日程与结构化实体，并按 Markdown 与 SQLite（FTS5）双轨归档。

> **安全边界**：本服务仅做单向采集与只读提取，不具备向手机或第三方发送消息的能力。

---

## 核心特性

- **毫秒级异步入库 + 后台 AI 提炼**：`/api/ingest` 默认立即落库返回（状态 `processing`），后台并发调用大模型提取要点、待办与实体，Share Extension / 快捷指令不再超时卡顿；失败保留原文和图片并支持一键重试。
- **结构化信息可操作、可纠偏**：
  - 独立 **行动中心（待办 / 取件码与单号 / 日程）**：待办可勾选完成、取件码一键复制，iOS 端一键写入苹果「提醒事项」与「日历」；
  - 支持 **手动编辑与重新归类**（`PATCH /api/items/{id}`），修正 AI 误判的标题、分类、重要度或项目分组；
  - 支持 **原始截图回看与大图预览**（`GET /api/items/{id}/image`）。
- **解耦的收件箱与流式 AI 助手**：
  - 后端聚合分组（`/api/groups`）+ 分页加载 + SQLite FTS5 全文检索，无 150 条截断；
  - 紧凑可展开卡片 + 精准未读管理（点击展开再标已读，不再误清未读）；
  - AI 对话独立侧栏/标签页，支持 **SSE 实时流式输出**、**Markdown 渲染** 与 **服务端多端对话历史同步**。
- **全端原生生态**：
  - **Web + 移动端 PWA**：默认收起高级筛选、快捷分诊标签、直接 `Ctrl/Cmd+V` 粘贴截图或拖拽上传、内置接入向导与测试推送、移除前端明文密码存储（改用 `HttpOnly` 会话 Cookie）；
  - **macOS 菜单栏客户端**（`client-macos/`）：菜单栏常驻未读角标、关闭窗口隐藏不退出、支持在偏好设置中修改服务器/Token、内置**本地监听 macOS 通知中心数据库**（类似 NotiForward，支持本地过滤）、快速浮窗录入与高优系统桌面提醒；
  - **iOS 原生客户端**（`client-ios/`）：SwiftUI 5 Tab 界面 + 原生 `AppIntent` 快捷指令动作（免写 URL/JSON，可绑 Action Button）+ Share Extension 秒存与离线队列 + WidgetKit 桌面/锁屏小组件 + Face ID 应用锁。

---

## 目录结构

```text
notify-vault/
├── server/
│   ├── app/
│   │   ├── main.py          # FastAPI 接口（异步入库、分组、待办/单号、原图、SSE 流式对话、PWA）
│   │   ├── auth.py          # scrypt 不可逆密码与 HttpOnly 会话签发
│   │   ├── extractor.py     # LLM 结构化提取与 SSE 流式对话
│   │   ├── storage.py       # SQLite (FTS5 + 对话持久化 + 状态管理) + Markdown 双轨归档
│   │   ├── config.py        # 环境变量配置
│   │   └── static/
│   │       └── index.html   # 响应式收件箱 + AI 侧栏 + 行动中心 + PWA 前端
│   ├── requirements.txt
│   └── .env.example
├── client-macos/
│   ├── main.swift           # macOS 菜单栏客户端（本地通知中心捕获 + 快速录入 + 桌面提醒）
│   ├── Info.plist
│   └── build.sh             # 一键编译安装脚本
├── client-ios/
│   ├── NotifyVault.xcodeproj # 原生 iOS SwiftUI 工程（主 App + Share Extension + Widget）
│   ├── Shared/              # 数据模型、Keychain、API 客户端、离线缓存、Markdown 渲染
│   ├── NotifyVault/         # 主 App（收件箱、行动中心、AppIntents、EventKit、Face ID）
│   ├── NotifyVaultShareExtension/ # 系统分享面板秒存扩展
│   ├── NotifyVaultWidget/   # 桌面与锁屏小组件
│   └── README.md            # 真机部署指南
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
uvicorn app.main:app --host 0.0.0.0 --port 8000
```

登录 Web 后可直接在左侧 **「接入向导」** 页面一键发送测试通知并复制各类采集配置。

### 2. 编译安装 macOS 原生客户端

```bash
cd client-macos
SERVER_URL="https://YOUR_SERVER_DOMAIN/" ./build.sh
```

安装到 `/Applications/VaultClient.app` 后，按 `⌘,` 打开偏好设置填入 `VAULT_TOKEN` 即可开启「自动捕获 Mac 通知」与快速录入浮窗。

### 3. iPhone 使用方式（PWA 免安装 / 原生客户端）

- **方式 A（推荐，免 Xcode、永不过期）：iOS PWA 添加到主屏幕**
  1. 用 iPhone Safari 打开你的服务地址并登录；
  2. 点击底部分享按钮 → **「添加到主屏幕」**，桌面即生成独立全屏绿色图标 App，自动适配灵动岛与底部手势条，支持左滑返回与微信风格底栏。
- **方式 B（原生 iOS 客户端）**：详见 [client-ios/README.md](client-ios/README.md)。支持原生 `AppIntent`（短信/邮件自动化及 Action Button 截屏归档）、系统分享面板秒存与桌面/锁屏小组件。

## License

[MIT](LICENSE)
