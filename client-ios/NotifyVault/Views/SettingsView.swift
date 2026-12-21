import SwiftUI
import UIKit

struct SettingsView: View {
    @EnvironmentObject private var store: VaultStore

    @State private var showChangePassword = false
    @State private var showLogoutConfirm = false
    @State private var showShortcutsGuide = false
    @State private var vaultTokenDraft = ""
    @State private var tokenSavedToast = false
    @State private var testStatusMessage: String?
    @State private var isSendingTest = false

    private let bioType = BiometricAuth.currentBiometricType()

    var body: some View {
        NavigationStack {
            List {
                // Account header
                Section {
                    HStack(spacing: 14) {
                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                            .fill(VaultTheme.green)
                            .frame(width: 54, height: 54)
                            .overlay(
                                Text(avatarLabel)
                                    .font(.title3.weight(.bold))
                                    .foregroundStyle(.white)
                            )

                        VStack(alignment: .leading, spacing: 4) {
                            Text(store.username.isEmpty ? "已登录用户" : store.username)
                                .font(.headline)
                            Text(store.serverURL)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                            if !store.modelName.isEmpty {
                                Text("提取模型：\(store.modelName)")
                                    .font(.caption2)
                                    .foregroundStyle(.tertiary)
                            }
                        }
                    }
                    .padding(.vertical, 4)
                }

                // Stats overview
                if let st = store.stats {
                    Section("归档统计") {
                        statRow("有效归档总数", value: "\(st.totalUseful) 条")
                        statRow("今日新增", value: "\(st.todayUseful) 条")
                        statRow("未读消息", value: "\(st.unreadUseful) 条", highlight: st.unreadUseful > 0)
                        statRow("待办事项", value: "\(st.pendingTodos) 项", highlight: st.pendingTodos > 0)
                        statRow("高优先事项", value: "\(st.highPriority) 条")
                        statRow("已拦截噪音/验证码", value: "\(st.totalNoise) 条")
                    }
                }

                // Security & App preferences
                Section("安全与隐私") {
                    if BiometricAuth.canUseDeviceAuthentication() {
                        Toggle(isOn: $store.biometricLockEnabled) {
                            Label("启用 \(bioType.displayName) 解锁", systemImage: bioType.systemImage)
                        }
                        .tint(VaultTheme.green)
                    }

                    Button {
                        showChangePassword = true
                    } label: {
                        Label("修改登录密码", systemImage: "key.fill")
                            .foregroundStyle(.primary)
                    }

                    Button {
                        Task {
                            let granted = await VaultNotificationManager.shared.requestAuthorization()
                            if granted {
                                VaultNotificationManager.shared.postLocalNotification(
                                    title: "Notify Vault 通知已开启",
                                    body: "新取件码、AI 等决策及高优先消息将实时提醒你。"
                                )
                            }
                        }
                    } label: {
                        Label("开启 / 测试系统通知提醒", systemImage: "bell.badge.fill")
                            .foregroundStyle(.primary)
                    }
                }

                // Capture & Integrations
                Section {
                    Button {
                        showShortcutsGuide = true
                    } label: {
                        Label("iPhone / Mac 采集与快捷指令指引", systemImage: "bolt.horizontal.circle")
                            .foregroundStyle(.primary)
                    }

                    Button {
                        Task { await triggerTestIngest() }
                    } label: {
                        HStack {
                            Label("发送一条测试通知（验证端到端）", systemImage: "paperplane.circle")
                                .foregroundStyle(.primary)
                            Spacer()
                            if isSendingTest {
                                ProgressView().controlSize(.small)
                            }
                        }
                    }
                    .disabled(isSendingTest)

                    if let testStatusMessage {
                        Text(testStatusMessage)
                            .font(.caption)
                            .foregroundStyle(VaultTheme.green)
                    }

                    VStack(alignment: .leading, spacing: 8) {
                        Text("快捷写入令牌 VAULT_TOKEN（可选）")
                            .font(.subheadline)
                        Text("仅具备写入权限，可用于生成 Webhook URL，或在开启 App Group 时共享给系统分享扩展与小组件。")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        HStack(spacing: 8) {
                            SecureField("粘贴服务端的 VAULT_TOKEN", text: $vaultTokenDraft)
                                .textInputAutocapitalization(.never)
                                .autocorrectionDisabled()
                            Button(tokenSavedToast ? "已保存" : "保存") {
                                store.saveVaultToken(vaultTokenDraft)
                                tokenSavedToast = true
                                Task {
                                    try? await Task.sleep(for: .seconds(1.5))
                                    tokenSavedToast = false
                                }
                            }
                            .buttonStyle(.bordered)
                            .tint(VaultTheme.green)
                        }
                    }
                    .padding(.vertical, 4)
                } header: {
                    Text("采集集成")
                } footer: {
                    Text(VaultCredentialsStore.shared.isUsingAppGroup
                         ? "App Group 已生效：主 App、分享扩展与桌面小组件自动共享配置与数据。"
                         : "独立沙盒模式（兼容免费 Apple ID）：原生 AppIntent 快捷指令可直接使用主 App 凭证；首次使用系统分享面板时填写一次地址与令牌即可。")
                }

                // Maintenance actions
                Section("同步与操作") {
                    if store.pendingQueueCount > 0 {
                        Button {
                            Task { await store.flushPendingIngests() }
                        } label: {
                            Label("上传 \(store.pendingQueueCount) 条本地离线队列", systemImage: "icloud.and.arrow.up")
                                .foregroundStyle(VaultTheme.green)
                        }
                    }

                    Button {
                        Task { await store.refreshAll() }
                    } label: {
                        Label("立即同步服务器数据", systemImage: "arrow.clockwise")
                    }

                    Button {
                        Task { await store.markAllRead() }
                    } label: {
                        Label("将所有消息标为已读", systemImage: "checkmark.circle")
                    }
                }

                Section {
                    Button("退出登录", role: .destructive) {
                        showLogoutConfirm = true
                    }
                    .frame(maxWidth: .infinity, alignment: .center)
                }
            }
            .navigationTitle("我的")
            .navigationBarTitleDisplayMode(.inline)
            .onAppear {
                vaultTokenDraft = store.savedVaultToken
            }
            .sheet(isPresented: $showChangePassword) {
                ChangePasswordSheet()
            }
            .sheet(isPresented: $showShortcutsGuide) {
                ShortcutsGuideSheet(serverURL: store.serverURL, vaultToken: store.savedVaultToken)
            }
            .confirmationDialog("确定退出当前账号？退出后将清除本机保存的密码。", isPresented: $showLogoutConfirm, titleVisibility: .visible) {
                Button("退出登录", role: .destructive) {
                    Task { await store.logout() }
                }
                Button("取消", role: .cancel) {}
            }
        }
    }

    private var avatarLabel: String {
        guard !store.username.isEmpty else { return "V" }
        return String(store.username.suffix(2))
    }

    private func statRow(_ title: String, value: String, highlight: Bool = false) -> some View {
        HStack {
            Text(title)
            Spacer()
            Text(value)
                .foregroundStyle(highlight ? VaultTheme.danger : .secondary)
                .fontWeight(highlight ? .semibold : .regular)
        }
    }

    private func triggerTestIngest() async {
        isSendingTest = true
        testStatusMessage = nil
        defer { isSendingTest = false }
        do {
            let res = try await store.sendTestIngest()
            testStatusMessage = "已生成测试记录「\(res.item.title)」，请切到「消息」或「待办」查看。"
        } catch {
            testStatusMessage = "发送失败：\(error.localizedDescription)"
        }
    }
}

private struct ChangePasswordSheet: View {
    @EnvironmentObject private var store: VaultStore
    @Environment(\.dismiss) private var dismiss

    @State private var currentPwd = ""
    @State private var newPwd = ""
    @State private var confirmPwd = ""
    @State private var isSaving = false
    @State private var message: String?
    @State private var isError = false

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    SecureField("当前密码", text: $currentPwd)
                    SecureField("新密码", text: $newPwd)
                    SecureField("确认新密码", text: $confirmPwd)
                } footer: {
                    Text("服务端采用 scrypt + 16 字节随机盐不可逆加密，永不存明文。")
                }

                if let message {
                    Section {
                        Text(message)
                            .foregroundStyle(isError ? VaultTheme.danger : VaultTheme.green)
                    }
                }
            }
            .navigationTitle("修改密码")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("保存") {
                        Task { await submit() }
                    }
                    .disabled(isSaving || currentPwd.isEmpty || newPwd.isEmpty || confirmPwd.isEmpty)
                }
            }
        }
    }

    private func submit() async {
        guard newPwd == confirmPwd else {
            isError = true
            message = "两次输入的新密码不一致"
            return
        }
        isSaving = true
        defer { isSaving = false }
        do {
            let msg = try await store.changePassword(currentPassword: currentPwd, newPassword: newPwd)
            isError = false
            message = msg
            try? await Task.sleep(for: .milliseconds(800))
            dismiss()
        } catch {
            isError = true
            message = error.localizedDescription
        }
    }
}

private struct ShortcutsGuideSheet: View {
    @Environment(\.dismiss) private var dismiss
    let serverURL: String
    let vaultToken: String

    @State private var copied = false

    private var smsIngestURL: String {
        let tokenPart = vaultToken.isEmpty ? "YOUR_VAULT_TOKEN" : vaultToken
        return "\(serverURL)/api/ingest?source=message&token=\(tokenPart)"
    }

    var body: some View {
        NavigationStack {
            List {
                Section("推荐方式 1：原生快捷指令动作（免写 URL / JSON）") {
                    Text("本 App 已内置 iOS 原生 AppIntent！打开系统「快捷指令」→「自动化」→「+」→ 选择「信息」或「电子邮件」触发器，设为「立即运行」。")
                    Text("在动作里直接搜索「关键信息库」，选择「存入关键信息库」，把短信内容/邮件正文连到“正文内容”即可，无需手写 URL 和 JSON。")
                    Text("你也可以在 iPhone「设置 → 操作按钮 → 快捷指令」中绑定「截图存入关键信息库」，随时一键截屏归档。")
                }

                Section("推荐方式 2：系统「分享」面板秒存") {
                    Text("在微信、相册、Safari、备忘录等任意 App 中点系统「分享」按钮，选择「关键信息库」，点击「一键秒存」即可 0.5 秒归档，AI 在后台自动提炼。")
                }

                Section("方式 3：Mac 客户端自动捕获 & 通用 Webhook") {
                    Text("在 macOS 上安装新版 VaultClient 后，可直接开启「监听 Mac 通知中心」，无需配置快捷指令即可自动同步所有选定 App 通知。")
                    Text("如需配合 Android SmsForwarder 或自定义 Webhook，可复制以下接口地址：")
                        .font(.caption)
                        .foregroundStyle(.secondary)

                    Text(smsIngestURL)
                        .font(.system(.caption, design: .monospaced))
                        .textSelection(.enabled)

                    Button {
                        UIPasteboard.general.string = smsIngestURL
                        copied = true
                    } label: {
                        Label(copied ? "已复制到剪贴板" : "复制 Webhook URL", systemImage: copied ? "checkmark" : "doc.on.doc")
                    }
                }
            }
            .navigationTitle("全端采集指引")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") { dismiss() }
                }
            }
        }
    }
}
