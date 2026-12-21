# Notify Vault — Agent Guidelines

## 安全红线（必须遵守）
- 本仓库为公开开源项目，**严禁**将真实服务器 IP、域名、SSH 配置、`VAULT_TOKEN`、`DEEPSEEK_API_KEY`、`auth.json`、`data/` 或任何个人数据提交到 git。
- 个人部署环境与远程服务器信息仅保存在被 `.gitignore` 忽略的本地文件 `AGENTS.local.md` 中；执行部署/重启服务端前请先读取 `AGENTS.local.md`。

## 项目结构
- `server/app/`：FastAPI 后端 + 静态前端（`static/index.html`、`manifest.webmanifest`、`sw.js`、`static/icons/`）
- `client-macos/`：原生 macOS 菜单栏客户端
- `client-ios/`：原生 iOS SwiftUI 客户端（含 Share Extension 与 Widget）
- `deploy/`：systemd 服务模板

## 变更与验证约定
- 修改后端 Python 代码后运行 `python3 -m py_compile server/app/*.py` 检查语法；
- 修改 `server/app/static/index.html` 或 `sw.js` 后验证 JS 语法与 PWA 资源路由（`/manifest.webmanifest`、`/sw.js`、`/apple-touch-icon.png`、`/icons/icon-180.png`）；
- 部署远程服务端前务必先备份线上 `app/` 目录，保留线上 `.env` 与 `data/` 不被覆盖，重启后验证 `/health` 返回 `200 OK`；
- **每次更新部署后，必须同步重新编译并重启本地 macOS 客户端**（参考 `AGENTS.local.md` 中的 `SERVER_URL` 执行 `./client-macos/build.sh` 并重启 `/Applications/VaultClient.app`）。
