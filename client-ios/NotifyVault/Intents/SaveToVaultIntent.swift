import AppIntents
import Foundation
import UIKit
import UniformTypeIdentifiers

/// Native iOS 17+ App Intent: lets users save text/SMS/clipboard directly to Notify Vault
/// from Shortcuts, Siri, or the iPhone Action Button — zero manual URL/JSON setup required!
struct SaveTextToVaultIntent: AppIntent {
    static var title: LocalizedStringResource = "存入关键信息库"
    static var description = IntentDescription("将文本、短信、邮件或剪贴板内容一键归档到 Notify Vault，由 AI 自动提炼待办与实体。")
    static var openAppWhenRun: Bool = false

    @Parameter(title: "正文内容")
    var content: String

    @Parameter(title: "来源软件或项目（可选）", default: "")
    var appName: String

    @Parameter(title: "发件人（可选）", default: "")
    var sender: String

    @Parameter(title: "来源渠道", default: "message")
    var source: String

    func perform() async throws -> some IntentResult & ProvidesDialog {
        let creds = VaultCredentialsStore.shared
        let serverURL = creds.serverURL
        let token = creds.vaultToken ?? creds.sessionToken ?? ""
        let trimmed = content.trimmingCharacters(in: .whitespacesAndNewlines)

        guard !trimmed.isEmpty else {
            return .result(dialog: "内容为空，未执行归档。")
        }
        guard !serverURL.isEmpty, !token.isEmpty else {
            return .result(dialog: "请先打开「关键信息库」App 登录服务器，再使用快捷指令动作。")
        }

        let api = VaultAPIClient()
        do {
            let res = try await api.ingest(
                baseURL: serverURL,
                token: token,
                source: source.isEmpty ? "message" : source,
                appName: appName,
                sender: sender,
                content: trimmed,
                asyncMode: true
            )
            if res.status == "duplicate" {
                return .result(dialog: "信息库中已存在相同记录（已自动去重）。")
            }
            return .result(dialog: "已秒存到关键信息库，AI 正在后台提炼要点。")
        } catch {
            VaultOfflineCache.shared.enqueuePending(
                PendingIngestPayload(
                    source: source.isEmpty ? "message" : source,
                    appName: appName,
                    sender: sender,
                    content: trimmed
                )
            )
            return .result(dialog: "当前网络不可用，已存入本地离线队列，打开 App 后自动同步。")
        }
    }
}

/// Native iOS 17+ App Intent for one-tap screenshot / image archiving (great for iPhone Action Button).
struct SaveImageToVaultIntent: AppIntent {
    static var title: LocalizedStringResource = "截图存入关键信息库"
    static var description = IntentDescription("上传截图或图片到 Notify Vault，自动调用多模态模型识别并提取关键信息。")
    static var openAppWhenRun: Bool = false

    @Parameter(title: "图片 / 截图", supportedTypeIdentifiers: ["public.image"])
    var image: IntentFile

    @Parameter(title: "补充说明（可选）", default: "")
    var note: String

    func perform() async throws -> some IntentResult & ProvidesDialog {
        let creds = VaultCredentialsStore.shared
        let serverURL = creds.serverURL
        let token = creds.vaultToken ?? creds.sessionToken ?? ""

        guard !serverURL.isEmpty, !token.isEmpty else {
            return .result(dialog: "请先打开「关键信息库」App 登录服务器。")
        }

        let rawData = image.data
        let compressed: Data
        if let uiImage = UIImage(data: rawData), let jpeg = uiImage.jpegData(compressionQuality: 0.8) {
            compressed = jpeg
        } else {
            compressed = rawData
        }

        let api = VaultAPIClient()
        do {
            _ = try await api.ingest(
                baseURL: serverURL,
                token: token,
                source: "screenshot",
                content: note,
                imageData: compressed,
                asyncMode: true
            )
            return .result(dialog: "截图已上传，AI 正在后台识别提取关键信息。")
        } catch {
            VaultOfflineCache.shared.enqueuePending(
                PendingIngestPayload(
                    source: "screenshot",
                    content: note,
                    imageData: compressed
                )
            )
            return .result(dialog: "网络异常，截图已加入离线队列，稍后自动同步。")
        }
    }
}

struct NotifyVaultShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(
            intent: SaveTextToVaultIntent(),
            phrases: [
                "用\(.applicationName)归档信息",
                "存入\(.applicationName)",
            ],
            shortTitle: "存入信息库",
            systemImageName: "tray.and.arrow.down.fill"
        )
        AppShortcut(
            intent: SaveImageToVaultIntent(),
            phrases: [
                "用\(.applicationName)识别截图",
            ],
            shortTitle: "截图存入信息库",
            systemImageName: "photo.badge.plus"
        )
    }
}
