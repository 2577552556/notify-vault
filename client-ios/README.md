# Notify Vault · iOS 原生客户端（SwiftUI v2）

专为 iPhone 打造的原生 SwiftUI 客户端（支持 iOS 17.0+，零第三方依赖），包含三个 Target：
- 主应用 **`NotifyVault`**（含原生 `AppIntents` 快捷指令动作 & `EventKit` 日历/提醒事项联动）
- 系统分享扩展 **`NotifyVaultShareExtension`**（「存入关键信息库」，0.5 秒异步秒存 + 离线队列）
- 桌面与锁屏小组件 **`NotifyVaultWidget`**（`systemSmall` / `systemMedium` / 锁屏 `accessoryRectangular`）

## 核心亮点

- **现代收件箱分诊体验**：
  - 底部 5 个原生 Tab：`消息`（未读角标）、`待办`（行动中心：可勾选待办 + 取件码一键复制 + 日程加日历）、`录入`、`汇总`、`我的`；
  - 后端聚合分组 + 无限分页加载 + 快速筛选条（全部 / 仅未读 / 高优先 / 含待办 / AI 提取中）；
  - 会话内 **「归档记录」与「AI 助手」分离**：默认紧凑卡片、自动定位首条未读且不误清未读、支持编辑修正 AI 分类、支持查看原始截图大图；
  - AI 助手支持 **SSE 实时流式输出**、**Markdown 排版渲染** 与 **服务端多端同步对话历史**。
- **零摩擦采集体系**：
  - **原生 `AppIntent` 动作**：装完 App 后，系统「快捷指令」里直接出现「存入关键信息库」「截图存入关键信息库」，免手写 URL 与 JSON，可直接绑定到 iPhone 侧边操作按钮（Action Button）；
  - **Share Extension 秒存**：异步入库、0.5 秒自动关闭弹窗，弱网自动写入本地离线队列；
  - **EventKit 联动**：待办一键写入苹果「提醒事项」，日程一键写入苹果「日历」。
- **秒开离线缓存与安全**：
  - 冷启动先渲染本地缓存，再静默刷新；
  - Keychain 凭证存储 + Face ID / Touch ID 应用锁。

## 部署到 iPhone 步骤

1. 双击打开 `client-ios/NotifyVault.xcodeproj`。
2. 分别选中 **`NotifyVault`**、**`NotifyVaultShareExtension`**、**`NotifyVaultWidget`** 三个 Target → **Signing & Capabilities**：
   - 勾选 **Automatically manage signing** 并选择你的 Apple ID Team；
   - 将 Bundle ID 改为统一前缀：
     - `com.你的名字.notifyvault`
     - `com.你的名字.notifyvault.share`
     - `com.你的名字.notifyvault.widget`
   - 若拥有付费开发者账号，可为三个 Target 添加 **App Groups** (`group.com.notifyvault.ios`)，主 App、分享扩展与桌面小组件即可无缝共享登录态与缓存快照。
3. 连接 iPhone，在 Xcode 顶部选择真机并按 `⌘R` 运行。
