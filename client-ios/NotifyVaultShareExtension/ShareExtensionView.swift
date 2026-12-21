import SwiftUI
import UIKit
import UniformTypeIdentifiers

struct ShareExtensionView: View {
    let extensionContext: NSExtensionContext?
    let onDismiss: () -> Void

    private let api = VaultAPIClient()
    private let creds = VaultCredentialsStore.shared
    private let cache = VaultOfflineCache.shared

    @State private var isLoadingAttachments = true
    @State private var sharedText = ""
    @State private var sharedImage: UIImage?
    @State private var sharedImageData: Data?
    @State private var source = "note"
    @State private var appName = ""
    @State private var sender = ""
    @State private var showMoreMeta = false

    // Quick config fallback (when App Group is not enabled, e.g., Free Apple ID)
    @State private var needsSetup = false
    @State private var setupServerURL = ""
    @State private var setupAuthMode = 0
    @State private var setupVaultToken = ""
    @State private var setupUsername = ""
    @State private var setupPassword = ""
    @State private var setupError: String?
    @State private var isSavingSetup = false

    @State private var isUploading = false
    @State private var resultMessage: String?
    @State private var resultIsError = false

    var body: some View {
        NavigationStack {
            Group {
                if needsSetup {
                    setupForm
                } else {
                    shareForm
                }
            }
            .navigationTitle("存入关键信息库")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { onDismiss() }
                }

                if !needsSetup {
                    ToolbarItem(placement: .topBarTrailing) {
                        Button {
                            loadConfigIntoSetupForm()
                            needsSetup = true
                        } label: {
                            Image(systemName: "gearshape")
                        }
                        .accessibilityLabel("服务器设置")
                    }
                }
            }
        }
        .tint(VaultTheme.green)
        .task {
            checkStoredCredentials()
            await extractAttachments()
        }
    }

    // MARK: - Main Share Form (1-Tap Instant Async Save)

    private var shareForm: some View {
        Form {
            if isLoadingAttachments {
                Section {
                    HStack(spacing: 10) {
                        ProgressView()
                        Text("正在读取分享内容...")
                            .foregroundStyle(.secondary)
                    }
                }
            } else {
                Section {
                    Button {
                        Task { await upload() }
                    } label: {
                        HStack(spacing: 8) {
                            if isUploading {
                                ProgressView()
                                    .tint(.white)
                            }
                            Text(isUploading ? "正在秒速入库..." : "一键秒存（后台 AI 提炼）")
                                .font(.headline)
                        }
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 6)
                    }
                    .listRowBackground(VaultTheme.green)
                    .foregroundStyle(.white)
                    .disabled(isUploading || (sharedText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && sharedImageData == nil))
                }

                if let resultMessage {
                    Section {
                        Label(resultMessage, systemImage: resultIsError ? "xmark.circle.fill" : "checkmark.circle.fill")
                            .foregroundStyle(resultIsError ? VaultTheme.danger : VaultTheme.green)
                            .font(.subheadline.weight(.medium))
                    }
                }

                if let image = sharedImage {
                    Section("截图 / 图片") {
                        Image(uiImage: image)
                            .resizable()
                            .scaledToFit()
                            .frame(maxHeight: 190)
                            .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                    }
                }

                Section("正文 / 链接") {
                    TextEditor(text: $sharedText)
                        .frame(minHeight: 88)
                }

                Section {
                    DisclosureGroup("补充来源信息（可选，AI 会自动识别）", isExpanded: $showMoreMeta) {
                        Picker("来源渠道", selection: $source) {
                            ForEach(VaultCatalog.ingestSources, id: \.code) { s in
                                Text(s.label).tag(s.code)
                            }
                        }
                        TextField("来源软件 / 项目（如 微信 / Safari）", text: $appName)
                        TextField("发件人（可选）", text: $sender)
                    }
                    .font(.subheadline)
                }
            }
        }
    }

    // MARK: - One-time Setup Form

    private var setupForm: some View {
        Form {
            Section {
                TextField("https://vault.example.com", text: $setupServerURL)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .keyboardType(.URL)
            } header: {
                Text("服务器地址")
            } footer: {
                Text("首次在系统分享面板使用时配置一次即可，凭证会安全保存在 iOS 钥匙串中。")
            }

            Section("鉴权方式") {
                Picker("方式", selection: $setupAuthMode) {
                    Text("VAULT_TOKEN（推荐）").tag(0)
                    Text("账号密码登录").tag(1)
                }
                .pickerStyle(.segmented)

                if setupAuthMode == 0 {
                    SecureField("输入服务端 VAULT_TOKEN", text: $setupVaultToken)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                } else {
                    TextField("账号", text: $setupUsername)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                    SecureField("密码", text: $setupPassword)
                }
            }

            if let setupError {
                Section {
                    Text(setupError)
                        .font(.footnote)
                        .foregroundStyle(VaultTheme.danger)
                }
            }

            Section {
                Button {
                    Task { await saveSetup() }
                } label: {
                    HStack(spacing: 8) {
                        if isSavingSetup {
                            ProgressView().tint(.white)
                        }
                        Text(isSavingSetup ? "正在验证..." : "保存并继续")
                            .font(.headline)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 6)
                }
                .listRowBackground(VaultTheme.green)
                .foregroundStyle(.white)
                .disabled(isSavingSetup || setupServerURL.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
    }

    // MARK: - Logic

    private func checkStoredCredentials() {
        let hasServer = !creds.serverURL.isEmpty
        let hasToken = !(creds.sessionToken ?? "").isEmpty || !(creds.vaultToken ?? "").isEmpty
        needsSetup = !(hasServer && hasToken)
        if needsSetup {
            loadConfigIntoSetupForm()
        }
    }

    private func loadConfigIntoSetupForm() {
        setupServerURL = creds.serverURL
        setupVaultToken = creds.vaultToken ?? ""
        setupUsername = creds.username
        setupError = nil
    }

    private func saveSetup() async {
        setupError = nil
        let normalized = VaultCredentialsStore.normalizeServerURL(setupServerURL)
        guard !normalized.isEmpty else {
            setupError = "请输入有效的服务器地址"
            return
        }

        isSavingSetup = true
        defer { isSavingSetup = false }

        if setupAuthMode == 0 {
            let trimmedToken = setupVaultToken.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmedToken.isEmpty else {
                setupError = "请输入 VAULT_TOKEN"
                return
            }
            do {
                _ = try await api.checkHealth(baseURL: normalized)
                creds.serverURL = normalized
                creds.vaultToken = trimmedToken
                needsSetup = false
            } catch {
                setupError = error.localizedDescription
            }
        } else {
            guard !setupUsername.isEmpty && !setupPassword.isEmpty else {
                setupError = "请输入账号和密码"
                return
            }
            do {
                let res = try await api.login(
                    baseURL: normalized,
                    username: setupUsername.trimmingCharacters(in: .whitespacesAndNewlines),
                    password: setupPassword
                )
                creds.serverURL = normalized
                creds.username = res.username
                creds.sessionToken = res.sessionToken
                needsSetup = false
            } catch {
                setupError = error.localizedDescription
            }
        }
    }

    private func extractAttachments() async {
        defer { isLoadingAttachments = false }
        guard let items = extensionContext?.inputItems as? [NSExtensionItem] else { return }

        var collectedTexts: [String] = []

        for item in items {
            if let attrText = item.attributedContentText?.string,
               !attrText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                collectedTexts.append(attrText.trimmingCharacters(in: .whitespacesAndNewlines))
            }

            guard let providers = item.attachments else { continue }
            for provider in providers {
                if sharedImage == nil && provider.hasItemConformingToTypeIdentifier(UTType.image.identifier) {
                    if let img = await loadImage(from: provider) {
                        sharedImage = img
                        sharedImageData = compress(img)
                        source = "screenshot"
                    }
                } else if provider.hasItemConformingToTypeIdentifier(UTType.url.identifier) {
                    if let url = await loadURL(from: provider) {
                        if !collectedTexts.contains(url.absoluteString) {
                            collectedTexts.append(url.absoluteString)
                        }
                    }
                } else if provider.hasItemConformingToTypeIdentifier(UTType.plainText.identifier) {
                    if let text = await loadText(from: provider) {
                        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
                        if !trimmed.isEmpty && !collectedTexts.contains(trimmed) {
                            collectedTexts.append(trimmed)
                        }
                    }
                }
            }
        }

        if !collectedTexts.isEmpty {
            sharedText = collectedTexts.joined(separator: "\n")
        }
    }

    private func upload() async {
        guard let token = activeIngestToken(), !creds.serverURL.isEmpty else {
            needsSetup = true
            return
        }

        isUploading = true
        resultMessage = nil
        resultIsError = false
        defer { isUploading = false }

        let trimmedContent = sharedText.trimmingCharacters(in: .whitespacesAndNewlines)
        do {
            let res = try await api.ingest(
                baseURL: creds.serverURL,
                token: token,
                source: source,
                appName: appName.trimmingCharacters(in: .whitespacesAndNewlines),
                sender: sender.trimmingCharacters(in: .whitespacesAndNewlines),
                content: trimmedContent,
                imageData: sharedImageData,
                asyncMode: true
            )
            resultIsError = false
            resultMessage = res.status == "duplicate"
                ? "已存在相同记录（自动去重）"
                : "已秒速入库，AI 正在后台提炼"
            try? await Task.sleep(for: .milliseconds(450))
            onDismiss()
        } catch let err as VaultAPIError where err.isUnauthorized {
            resultIsError = true
            resultMessage = "令牌或登录已过期，请点右上角设置重新配置"
        } catch {
            // Save to offline queue so user's share is never lost!
            cache.enqueuePending(
                PendingIngestPayload(
                    source: source,
                    appName: appName.trimmingCharacters(in: .whitespacesAndNewlines),
                    sender: sender.trimmingCharacters(in: .whitespacesAndNewlines),
                    content: trimmedContent,
                    imageData: sharedImageData
                )
            )
            resultIsError = false
            resultMessage = "网络暂不可用，已存入离线队列（打开 App 自动同步）"
            try? await Task.sleep(for: .milliseconds(900))
            onDismiss()
        }
    }

    private func activeIngestToken() -> String? {
        if let vt = creds.vaultToken, !vt.isEmpty { return vt }
        if let st = creds.sessionToken, !st.isEmpty { return st }
        return nil
    }

    private func loadText(from provider: NSItemProvider) async -> String? {
        await withCheckedContinuation { continuation in
            provider.loadItem(forTypeIdentifier: UTType.plainText.identifier, options: nil) { item, _ in
                if let str = item as? String {
                    continuation.resume(returning: str)
                } else if let data = item as? Data, let str = String(data: data, encoding: .utf8) {
                    continuation.resume(returning: str)
                } else {
                    continuation.resume(returning: nil)
                }
            }
        }
    }

    private func loadURL(from provider: NSItemProvider) async -> URL? {
        await withCheckedContinuation { continuation in
            provider.loadItem(forTypeIdentifier: UTType.url.identifier, options: nil) { item, _ in
                if let url = item as? URL {
                    continuation.resume(returning: url)
                } else if let str = item as? String, let url = URL(string: str) {
                    continuation.resume(returning: url)
                } else {
                    continuation.resume(returning: nil)
                }
            }
        }
    }

    private func loadImage(from provider: NSItemProvider) async -> UIImage? {
        await withCheckedContinuation { continuation in
            provider.loadItem(forTypeIdentifier: UTType.image.identifier, options: nil) { item, _ in
                if let img = item as? UIImage {
                    continuation.resume(returning: img)
                } else if let url = item as? URL, let data = try? Data(contentsOf: url), let img = UIImage(data: data) {
                    continuation.resume(returning: img)
                } else if let data = item as? Data, let img = UIImage(data: data) {
                    continuation.resume(returning: img)
                } else {
                    continuation.resume(returning: nil)
                }
            }
        }
    }

    private func compress(_ image: UIImage) -> Data? {
        let maxSide: CGFloat = 2048
        let size = image.size
        let output: UIImage
        if max(size.width, size.height) > maxSide {
            let scale = maxSide / max(size.width, size.height)
            let targetSize = CGSize(width: size.width * scale, height: size.height * scale)
            let renderer = UIGraphicsImageRenderer(size: targetSize)
            output = renderer.image { _ in
                image.draw(in: CGRect(origin: .zero, size: targetSize))
            }
        } else {
            output = image
        }
        return output.jpegData(compressionQuality: 0.82)
    }
}
