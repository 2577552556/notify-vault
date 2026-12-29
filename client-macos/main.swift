import Cocoa
import SQLite3
import UserNotifications
import WebKit

// MARK: - Persistent Preferences

final class MacVaultPrefs {
    static let shared = MacVaultPrefs()
    private let defaults = UserDefaults.standard

    private enum Keys {
        static let serverURL = "mac_vault_server_url"
        static let vaultToken = "mac_vault_ingest_token"
        static let captureEnabled = "mac_vault_capture_enabled"
        static let alertsEnabled = "mac_vault_high_alerts_enabled"
        static let excludedApps = "mac_vault_excluded_apps"
        static let lastRecID = "mac_vault_last_rec_id"
        static let notifDBPath = "mac_vault_notif_db_path"
        static let dailyChatSyncEnabled = "mac_vault_daily_chat_sync_enabled"
        static let dailyChatSyncTime = "mac_vault_daily_chat_sync_time"
        static let lastDailyChatSyncDay = "mac_vault_last_daily_chat_sync_day"
        static let axObserverEnabled = "mac_vault_ax_observer_enabled"
        static let chatBlacklist = "mac_vault_chat_blacklist"
    }

    var serverURL: URL {
        if let saved = defaults.string(forKey: Keys.serverURL)?.trimmingCharacters(in: .whitespacesAndNewlines),
           !saved.isEmpty,
           let url = URL(string: normalizeURL(saved)) {
            return url
        }
        if let envURL = ProcessInfo.processInfo.environment["VAULT_SERVER_URL"]?.trimmingCharacters(in: .whitespacesAndNewlines),
           !envURL.isEmpty,
           let url = URL(string: normalizeURL(envURL)) {
            return url
        }
        if let plistURL = Bundle.main.object(forInfoDictionaryKey: "VaultServerURL") as? String,
           !plistURL.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
           let url = URL(string: normalizeURL(plistURL)) {
            return url
        }
        return URL(string: "http://127.0.0.1:8000/")!
    }

    var serverURLString: String {
        get { serverURL.absoluteString }
        set {
            let cleaned = normalizeURL(newValue)
            defaults.set(cleaned, forKey: Keys.serverURL)
        }
    }

    var vaultToken: String {
        get { defaults.string(forKey: Keys.vaultToken) ?? "" }
        set { defaults.set(newValue.trimmingCharacters(in: .whitespacesAndNewlines), forKey: Keys.vaultToken) }
    }

    var captureEnabled: Bool {
        get { defaults.bool(forKey: Keys.captureEnabled) }
        set { defaults.set(newValue, forKey: Keys.captureEnabled) }
    }

    var alertsEnabled: Bool {
        get {
            if defaults.object(forKey: Keys.alertsEnabled) == nil { return true }
            return defaults.bool(forKey: Keys.alertsEnabled)
        }
        set { defaults.set(newValue, forKey: Keys.alertsEnabled) }
    }

    var excludedAppsText: String {
        get {
            defaults.string(forKey: Keys.excludedApps)
                ?? "com.apple.finder,com.apple.Music,com.apple.screencaptureui,com.notifyvault.client"
        }
        set { defaults.set(newValue, forKey: Keys.excludedApps) }
    }

    var excludedAppSet: Set<String> {
        Set(
            excludedAppsText
                .split(separator: ",")
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }
                .filter { !$0.isEmpty }
        )
    }

    var lastRecID: Int64 {
        get { Int64(defaults.integer(forKey: Keys.lastRecID)) }
        set { defaults.set(Int(newValue), forKey: Keys.lastRecID) }
    }

    var customNotifDBPath: String {
        get { defaults.string(forKey: Keys.notifDBPath) ?? "" }
        set { defaults.set(newValue, forKey: Keys.notifDBPath) }
    }

    var dailyChatSyncEnabled: Bool {
        get {
            if defaults.object(forKey: Keys.dailyChatSyncEnabled) == nil { return true }
            return defaults.bool(forKey: Keys.dailyChatSyncEnabled)
        }
        set { defaults.set(newValue, forKey: Keys.dailyChatSyncEnabled) }
    }

    var dailyChatSyncTime: String {
        get {
            let s = defaults.string(forKey: Keys.dailyChatSyncTime)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            return s.isEmpty ? "22:00" : s
        }
        set { defaults.set(newValue.trimmingCharacters(in: .whitespacesAndNewlines), forKey: Keys.dailyChatSyncTime) }
    }

    var lastDailyChatSyncDay: String {
        get { defaults.string(forKey: Keys.lastDailyChatSyncDay) ?? "" }
        set { defaults.set(newValue, forKey: Keys.lastDailyChatSyncDay) }
    }

    var axObserverEnabled: Bool {
        get {
            if defaults.object(forKey: Keys.axObserverEnabled) == nil { return true }
            return defaults.bool(forKey: Keys.axObserverEnabled)
        }
        set { defaults.set(newValue, forKey: Keys.axObserverEnabled) }
    }

    var chatBlacklistText: String {
        get { defaults.string(forKey: Keys.chatBlacklist) ?? "" }
        set { defaults.set(newValue, forKey: Keys.chatBlacklist) }
    }

    var chatBlacklistSet: Set<String> {
        Set(
            chatBlacklistText
                .split(whereSeparator: { $0 == "," || $0 == "，" })
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }
                .filter { !$0.isEmpty }
        )
    }

    func normalizeURL(_ raw: String) -> String {
        var s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !s.isEmpty else { return "http://127.0.0.1:8000/" }
        if !s.lowercased().hasPrefix("http://") && !s.lowercased().hasPrefix("https://") {
            s = "https://" + s
        }
        if !s.hasSuffix("/") { s += "/" }
        return s
    }
}

// MARK: - Local macOS Notification Center Monitor (inspired by NotiForward)

final class MacNotificationMonitor {
    private var timer: Timer?
    private var fileSource: DispatchSourceFileSystemObject?
    private var watchedFD: Int32 = -1
    private let queue = DispatchQueue(label: "com.notifyvault.mac.notifmonitor")
    private var isRunning = false
    var onStatusChange: ((String) -> Void)?

    func start() {
        stop()
        guard MacVaultPrefs.shared.captureEnabled else { return }
        guard !MacVaultPrefs.shared.vaultToken.isEmpty else {
            onStatusChange?("未配置 VAULT_TOKEN，已暂停捕获")
            return
        }
        guard let dbPath = resolveNotificationDBPath() else {
            onStatusChange?("未找到通知中心数据库，请在偏好设置中授权")
            return
        }
        isRunning = true
        onStatusChange?("监听中：\(URL(fileURLWithPath: dbPath).lastPathComponent)")

        // Initialize baseline rec_id so we only forward new notifications going forward
        if MacVaultPrefs.shared.lastRecID == 0 {
            queue.async { [weak self] in
                if let maxID = self?.readMaxRecID(dbPath: dbPath) {
                    MacVaultPrefs.shared.lastRecID = maxID
                }
            }
        }

        watchFile(dbPath: dbPath)
        timer = Timer.scheduledTimer(withTimeInterval: 6.0, repeats: true) { [weak self] _ in
            self?.scanAsync(dbPath: dbPath)
        }
    }

    func stop() {
        isRunning = false
        timer?.invalidate()
        timer = nil
        if let src = fileSource {
            fileSource = nil
            watchedFD = -1
            src.cancel() // cancelHandler closes fd safely once
        } else if watchedFD >= 0 {
            close(watchedFD)
            watchedFD = -1
        }
    }

    func resolveNotificationDBPath() -> String? {
        let fm = FileManager.default
        let custom = MacVaultPrefs.shared.customNotifDBPath.trimmingCharacters(in: .whitespacesAndNewlines)
        if !custom.isEmpty && fm.isReadableFile(atPath: custom) {
            return custom
        }
        let home = NSHomeDirectory()
        let candidates = [
            "\(home)/Library/Group Containers/group.com.apple.usernoted/db2/db",
            "\(home)/Library/Group Containers/group.com.apple.usernoted/db/db",
        ]
        for path in candidates where fm.isReadableFile(atPath: path) {
            return path
        }
        // Fallback: check Darwin user temp dir (older macOS)
        let tmpDir = NSTemporaryDirectory()
        let parent = URL(fileURLWithPath: tmpDir).deletingLastPathComponent().path
        let legacy = "\(parent)/0/com.apple.notificationcenter/db2/db"
        if fm.isReadableFile(atPath: legacy) {
            return legacy
        }
        return nil
    }

    private func watchFile(dbPath: String) {
        let walPath = dbPath + "-wal"
        let target = FileManager.default.fileExists(atPath: walPath) ? walPath : dbPath
        let fd = open(target, O_EVTONLY)
        guard fd >= 0 else { return }
        watchedFD = fd
        let source = DispatchSource.makeFileSystemObjectSource(
            fileDescriptor: fd,
            eventMask: [.write, .extend, .rename],
            queue: queue
        )
        source.setEventHandler { [weak self] in
            self?.scan(dbPath: dbPath)
        }
        source.setCancelHandler {
            close(fd)
        }
        fileSource = source
        source.resume()
    }

    private func scanAsync(dbPath: String) {
        guard isRunning else { return }
        queue.async { [weak self] in
            self?.scan(dbPath: dbPath)
        }
    }

    private func readMaxRecID(dbPath: String) -> Int64? {
        var db: OpaquePointer?
        guard sqlite3_open_v2(dbPath, &db, SQLITE_OPEN_READONLY | SQLITE_OPEN_NOMUTEX, nil) == SQLITE_OK else {
            return nil
        }
        defer { sqlite3_close(db) }
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, "SELECT COALESCE(MAX(rec_id), 0) FROM record", -1, &stmt, nil) == SQLITE_OK else {
            return nil
        }
        defer { sqlite3_finalize(stmt) }
        if sqlite3_step(stmt) == SQLITE_ROW {
            return sqlite3_column_int64(stmt, 0)
        }
        return nil
    }

    private func scan(dbPath: String) {
        guard MacVaultPrefs.shared.captureEnabled else { return }
        let token = MacVaultPrefs.shared.vaultToken
        guard !token.isEmpty else { return }

        var db: OpaquePointer?
        guard sqlite3_open_v2(dbPath, &db, SQLITE_OPEN_READONLY | SQLITE_OPEN_NOMUTEX, nil) == SQLITE_OK else {
            return
        }
        defer { sqlite3_close(db) }

        let lastID = MacVaultPrefs.shared.lastRecID
        let sql = """
            SELECT r.rec_id, COALESCE(a.identifier, ''), r.data
            FROM record r
            LEFT JOIN app a ON r.app_id = a.app_id
            WHERE r.rec_id > ?
            ORDER BY r.rec_id ASC
            LIMIT 25
        """
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { return }
        defer { sqlite3_finalize(stmt) }
        sqlite3_bind_int64(stmt, 1, lastID)

        let excluded = MacVaultPrefs.shared.excludedAppSet
        var maxSeen = lastID

        while sqlite3_step(stmt) == SQLITE_ROW {
            let recID = sqlite3_column_int64(stmt, 0)
            if recID > maxSeen { maxSeen = recID }

            let appID = sqlite3_column_text(stmt, 1).map { String(cString: $0) } ?? ""
            if excluded.contains(appID.lowercased()) { continue }

            guard let blobPtr = sqlite3_column_blob(stmt, 2) else { continue }
            let blobLen = Int(sqlite3_column_bytes(stmt, 2))
            guard blobLen > 0 else { continue }
            let blobData = Data(bytes: blobPtr, count: blobLen)

            guard let parsed = parseNotificationPlist(blobData, fallbackApp: appID) else { continue }
            if MacVaultPrefs.shared.dailyChatSyncEnabled,
               let chatApp = DailyChatCollector.isChatBundleID(appID) {
                // Silent daily dual-track: buffer WeChat / WeCom locally for once-a-day digest sync
                DailyChatCollector.shared.ingestFromNotification(
                    app: chatApp,
                    title: parsed.title,
                    subtitle: parsed.subtitle,
                    body: parsed.rawBody
                )
            } else {
                forwardToServer(
                    appName: parsed.appName,
                    title: parsed.title,
                    body: parsed.body,
                    token: token
                )
            }
        }

        if maxSeen > lastID {
            MacVaultPrefs.shared.lastRecID = maxSeen
        }
    }

    private func parseNotificationPlist(_ data: Data, fallbackApp: String) -> (appName: String, title: String, subtitle: String, rawBody: String, body: String)? {
        guard let root = try? PropertyListSerialization.propertyList(from: data, options: [], format: nil) as? [String: Any] else {
            return nil
        }
        let req = (root["req"] as? [String: Any]) ?? root
        let title = (req["titl"] as? String ?? req["title"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let subt = (req["subt"] as? String ?? req["subtitle"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let body = (req["body"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)

        let combined = [title, subt, body].filter { !$0.isEmpty }.joined(separator: "\n")
        guard !combined.isEmpty else { return nil }

        let rawApp = (root["app"] as? String ?? fallbackApp).trimmingCharacters(in: .whitespacesAndNewlines)
        let displayApp = friendlyAppName(forBundleID: rawApp)
        return (displayApp, title, subt, body, combined)
    }

    private func friendlyAppName(forBundleID bundleID: String) -> String {
        guard !bundleID.isEmpty else { return "Mac 通知" }
        if let appURL = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID),
           let bundle = Bundle(url: appURL),
           let name = (bundle.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String)
               ?? (bundle.object(forInfoDictionaryKey: "CFBundleName") as? String) {
            return name
        }
        return bundleID.split(separator: ".").last.map(String.init) ?? bundleID
    }

    private func forwardToServer(appName: String, title: String, body: String, token: String) {
        let base = MacVaultPrefs.shared.serverURL.absoluteString.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        guard let url = URL(string: "\(base)/api/ingest?source=mac_notification&async=1") else { return }

        var req = URLRequest(url: url, timeoutInterval: 15)
        req.httpMethod = "POST"
        req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        let payload: [String: Any] = [
            "source": "mac_notification",
            "app": appName,
            "sender": title,
            "title": title,
            "content": body,
            "async": true,
        ]
        req.httpBody = try? JSONSerialization.data(withJSONObject: payload)
        URLSession.shared.dataTask(with: req).resume()
    }
}

// MARK: - Quick Capture Floating Window

final class QuickCaptureWindowController: NSWindowController {
    private let textView = NSTextView()
    private let appField = NSTextField()
    private let statusLabel = NSTextField(labelWithString: "")
    private let imageBadge = NSTextField(labelWithString: "")
    private var attachedImageData: Data?
    private var attachedImageMime: String = "image/jpeg"

    convenience init() {
        let win = NSPanel(
            contentRect: NSRect(x: 0, y: 0, width: 480, height: 320),
            styleMask: [.titled, .closable, .resizable, .utilityWindow],
            backing: .buffered,
            defer: false
        )
        win.title = "快速录入 · Notify Vault"
        win.isFloatingPanel = true
        win.level = .floating
        win.center()
        self.init(window: win)
        buildUI()
    }

    private func buildUI() {
        guard let contentView = window?.contentView else { return }

        let root = NSStackView()
        root.orientation = .vertical
        root.alignment = .leading
        root.spacing = 10
        root.edgeInsets = NSEdgeInsets(top: 14, left: 16, bottom: 14, right: 16)
        root.translatesAutoresizingMaskIntoConstraints = false
        contentView.addSubview(root)
        NSLayoutConstraint.activate([
            root.topAnchor.constraint(equalTo: contentView.topAnchor),
            root.bottomAnchor.constraint(equalTo: contentView.bottomAnchor),
            root.leadingAnchor.constraint(equalTo: contentView.leadingAnchor),
            root.trailingAnchor.constraint(equalTo: contentView.trailingAnchor),
        ])

        appField.placeholderString = "来源软件/项目（可选，如 微信 / Cursor）"
        appField.translatesAutoresizingMaskIntoConstraints = false
        appField.widthAnchor.constraint(equalToConstant: 428).isActive = true
        root.addArrangedSubview(appField)

        let scroll = NSScrollView()
        scroll.hasVerticalScroller = true
        scroll.borderType = .bezelBorder
        scroll.translatesAutoresizingMaskIntoConstraints = false
        scroll.widthAnchor.constraint(equalToConstant: 428).isActive = true
        scroll.heightAnchor.constraint(equalToConstant: 140).isActive = true

        textView.font = NSFont.systemFont(ofSize: 13)
        textView.isRichText = false
        textView.autoresizingMask = [.width]
        scroll.documentView = textView
        root.addArrangedSubview(scroll)

        imageBadge.font = NSFont.systemFont(ofSize: 11)
        imageBadge.textColor = .secondaryLabelColor
        root.addArrangedSubview(imageBadge)

        let btnRow = NSStackView()
        btnRow.orientation = .horizontal
        btnRow.spacing = 8

        let pasteImgBtn = NSButton(title: "粘贴剪贴板截图", target: self, action: #selector(pasteImage))
        let clearBtn = NSButton(title: "清空", target: self, action: #selector(clearForm))
        let submitBtn = NSButton(title: "立即归档 (异步)", target: self, action: #selector(submit))
        submitBtn.bezelStyle = .rounded
        submitBtn.keyEquivalent = "\r"
        submitBtn.keyEquivalentModifierMask = .command

        btnRow.addArrangedSubview(pasteImgBtn)
        btnRow.addArrangedSubview(clearBtn)
        btnRow.addArrangedSubview(submitBtn)
        root.addArrangedSubview(btnRow)

        statusLabel.font = NSFont.systemFont(ofSize: 12)
        statusLabel.textColor = .secondaryLabelColor
        root.addArrangedSubview(statusLabel)
    }

    func present() {
        statusLabel.stringValue = ""
        showWindow(nil)
        window?.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        window?.makeFirstResponder(textView)
    }

    @objc private func pasteImage() {
        let pb = NSPasteboard.general
        if let png = pb.data(forType: .png) {
            attachedImageData = png
            attachedImageMime = "image/png"
            imageBadge.stringValue = "已附加剪贴板 PNG 截图 (\(png.count / 1024) KB)"
        } else if let tiff = pb.data(forType: .tiff),
                  let rep = NSBitmapImageRep(data: tiff),
                  let jpeg = rep.representation(using: .jpeg, properties: [.compressionFactor: 0.82]) {
            attachedImageData = jpeg
            attachedImageMime = "image/jpeg"
            imageBadge.stringValue = "已附加剪贴板 JPEG 截图 (\(jpeg.count / 1024) KB)"
        } else if let str = pb.string(forType: .string), !str.isEmpty {
            textView.string = str
            statusLabel.stringValue = "已粘贴剪贴板文本"
        } else {
            statusLabel.stringValue = "剪贴板中未检测到图片或文本"
        }
    }

    @objc private func clearForm() {
        textView.string = ""
        appField.stringValue = ""
        attachedImageData = nil
        imageBadge.stringValue = ""
        statusLabel.stringValue = ""
    }

    @objc private func submit() {
        let token = MacVaultPrefs.shared.vaultToken
        guard !token.isEmpty else {
            statusLabel.stringValue = "请先在「偏好设置 (⌘,)」中填入 VAULT_TOKEN"
            return
        }
        let text = textView.string.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty || attachedImageData != nil else {
            statusLabel.stringValue = "请输入文本或粘贴截图"
            return
        }

        statusLabel.stringValue = "正在秒速提交..."
        let base = MacVaultPrefs.shared.serverURL.absoluteString.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        guard let url = URL(string: "\(base)/api/ingest?source=clipboard&async=1") else { return }

        var req = URLRequest(url: url, timeoutInterval: 20)
        req.httpMethod = "POST"
        req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        var body: [String: Any] = [
            "source": attachedImageData != nil && text.isEmpty ? "screenshot" : "clipboard",
            "app": appField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines),
            "content": text,
            "async": true,
        ]
        if let img = attachedImageData {
            body["image_base64"] = "data:\(attachedImageMime);base64," + img.base64EncodedString()
        }
        req.httpBody = try? JSONSerialization.data(withJSONObject: body)

        URLSession.shared.dataTask(with: req) { [weak self] _, resp, err in
            DispatchQueue.main.async {
                if let err {
                    self?.statusLabel.stringValue = "提交失败：\(err.localizedDescription)"
                    return
                }
                let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
                if (200..<300).contains(code) {
                    self?.clearForm()
                    self?.statusLabel.stringValue = "已秒速归档，AI 正在后台提炼！"
                } else {
                    self?.statusLabel.stringValue = "服务端返回错误 HTTP \(code)"
                }
            }
        }.resume()
    }
}

// MARK: - Preferences Window

final class PreferencesWindowController: NSWindowController {
    private let serverField = NSTextField()
    private let tokenField = NSSecureTextField()
    private let excludedField = NSTextField()
    private let captureCheck = NSButton(checkboxWithTitle: "开启本地 Mac 通知中心自动捕获（类似 NotiForward）", target: nil, action: nil)
    private let alertsCheck = NSButton(checkboxWithTitle: "收到高优先级归档时弹出 macOS 系统通知", target: nil, action: nil)
    private let dailyChatCheck = NSButton(checkboxWithTitle: "微信 / 企业微信每日静默汇总同步一次（不实时刷屏）", target: nil, action: nil)
    private let axObserverCheck = NSButton(checkboxWithTitle: "启用辅助功能静默旁观（补齐免打扰群与自己发出的回复）", target: nil, action: nil)
    private let syncTimeField = NSTextField()
    private let chatBlacklistField = NSTextField()
    private let dbStatusLabel = NSTextField(labelWithString: "")
    var onSaved: (() -> Void)?

    convenience init() {
        let win = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 540, height: 470),
            styleMask: [.titled, .closable],
            backing: .buffered,
            defer: false
        )
        win.title = "偏好设置 · Notify Vault"
        win.center()
        self.init(window: win)
        buildUI()
    }

    private func buildUI() {
        guard let contentView = window?.contentView else { return }
        let stack = NSStackView()
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 10
        stack.edgeInsets = NSEdgeInsets(top: 16, left: 18, bottom: 16, right: 18)
        stack.translatesAutoresizingMaskIntoConstraints = false
        contentView.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: contentView.topAnchor),
            stack.bottomAnchor.constraint(equalTo: contentView.bottomAnchor),
            stack.leadingAnchor.constraint(equalTo: contentView.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: contentView.trailingAnchor),
        ])

        stack.addArrangedSubview(NSTextField(labelWithString: "服务器地址 (HTTPS 或局域网地址)："))
        serverField.translatesAutoresizingMaskIntoConstraints = false
        serverField.widthAnchor.constraint(equalToConstant: 480).isActive = true
        stack.addArrangedSubview(serverField)

        stack.addArrangedSubview(NSTextField(labelWithString: "快捷写入令牌 VAULT_TOKEN（用于自动捕获 Mac 通知和快速录入）："))
        tokenField.translatesAutoresizingMaskIntoConstraints = false
        tokenField.widthAnchor.constraint(equalToConstant: 480).isActive = true
        stack.addArrangedSubview(tokenField)

        stack.addArrangedSubview(captureCheck)
        stack.addArrangedSubview(alertsCheck)
        stack.addArrangedSubview(dailyChatCheck)
        stack.addArrangedSubview(axObserverCheck)

        let timeRow = NSStackView()
        timeRow.orientation = .horizontal
        timeRow.spacing = 8
        timeRow.addArrangedSubview(NSTextField(labelWithString: "每日汇总时间 (HH:mm)："))
        syncTimeField.translatesAutoresizingMaskIntoConstraints = false
        syncTimeField.widthAnchor.constraint(equalToConstant: 88).isActive = true
        syncTimeField.placeholderString = "22:00"
        timeRow.addArrangedSubview(syncTimeField)
        let axAuthBtn = NSButton(title: "授权辅助功能...", target: self, action: #selector(requestAXAuth))
        timeRow.addArrangedSubview(axAuthBtn)
        stack.addArrangedSubview(timeRow)

        stack.addArrangedSubview(NSTextField(labelWithString: "屏蔽微信/企微群名或联系人（逗号分隔，跳过水群）："))
        chatBlacklistField.translatesAutoresizingMaskIntoConstraints = false
        chatBlacklistField.widthAnchor.constraint(equalToConstant: 496).isActive = true
        chatBlacklistField.placeholderString = "如：摸鱼水群, 拼多多砍价群"
        stack.addArrangedSubview(chatBlacklistField)

        stack.addArrangedSubview(NSTextField(labelWithString: "本地忽略的 App Bundle ID（逗号分隔，命中则永不上传）："))
        excludedField.translatesAutoresizingMaskIntoConstraints = false
        excludedField.widthAnchor.constraint(equalToConstant: 480).isActive = true
        stack.addArrangedSubview(excludedField)

        let dbRow = NSStackView()
        dbRow.orientation = .horizontal
        dbRow.spacing = 8
        let authBtn = NSButton(title: "选择/授权通知中心数据库...", target: self, action: #selector(pickNotifDB))
        dbStatusLabel.font = NSFont.systemFont(ofSize: 11)
        dbStatusLabel.textColor = .secondaryLabelColor
        dbRow.addArrangedSubview(authBtn)
        dbRow.addArrangedSubview(dbStatusLabel)
        stack.addArrangedSubview(dbRow)

        let footer = NSStackView()
        footer.orientation = .horizontal
        footer.spacing = 8
        let cancelBtn = NSButton(title: "取消", target: self, action: #selector(closeWin))
        let saveBtn = NSButton(title: "保存并应用", target: self, action: #selector(saveAndApply))
        saveBtn.bezelStyle = .rounded
        saveBtn.keyEquivalent = "\r"
        footer.addArrangedSubview(cancelBtn)
        footer.addArrangedSubview(saveBtn)
        stack.addArrangedSubview(footer)
    }

    func present() {
        let p = MacVaultPrefs.shared
        serverField.stringValue = p.serverURLString
        tokenField.stringValue = p.vaultToken
        excludedField.stringValue = p.excludedAppsText
        captureCheck.state = p.captureEnabled ? .on : .off
        alertsCheck.state = p.alertsEnabled ? .on : .off
        dailyChatCheck.state = p.dailyChatSyncEnabled ? .on : .off
        axObserverCheck.state = p.axObserverEnabled ? .on : .off
        syncTimeField.stringValue = p.dailyChatSyncTime
        chatBlacklistField.stringValue = p.chatBlacklistText
        dbStatusLabel.stringValue = p.customNotifDBPath.isEmpty ? "自动检测系统默认路径" : p.customNotifDBPath
        showWindow(nil)
        window?.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    @objc private func pickNotifDB() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = false
        panel.canChooseFiles = true
        panel.showsHiddenFiles = true
        panel.directoryURL = URL(fileURLWithPath: "\(NSHomeDirectory())/Library/Group Containers/group.com.apple.usernoted")
        panel.message = "请选择通知中心数据库文件（通常为 db2/db 或 db/db）"
        if panel.runModal() == .OK, let url = panel.url {
            MacVaultPrefs.shared.customNotifDBPath = url.path
            dbStatusLabel.stringValue = url.path
        }
    }

    @objc private func closeWin() {
        window?.close()
    }

    @objc private func requestAXAuth() {
        _ = DailyChatCollector.isAccessibilityTrusted(prompt: true)
    }

    @objc private func saveAndApply() {
        let p = MacVaultPrefs.shared
        p.serverURLString = serverField.stringValue
        p.vaultToken = tokenField.stringValue
        p.excludedAppsText = excludedField.stringValue
        p.captureEnabled = (captureCheck.state == .on)
        p.alertsEnabled = (alertsCheck.state == .on)
        p.dailyChatSyncEnabled = (dailyChatCheck.state == .on)
        p.axObserverEnabled = (axObserverCheck.state == .on)
        p.dailyChatSyncTime = syncTimeField.stringValue
        p.chatBlacklistText = chatBlacklistField.stringValue
        DailyChatCollector.shared.refreshConfig()
        window?.close()
        onSaved?()
    }
}

// MARK: - Main AppDelegate

class AppDelegate: NSObject, NSApplicationDelegate, NSWindowDelegate, WKNavigationDelegate, WKUIDelegate, WKScriptMessageHandler, UNUserNotificationCenterDelegate {
    var window: NSWindow!
    var webView: WKWebView!
    var statusItem: NSStatusItem!
    var captureMenuItem: NSMenuItem!
    var monitorStatusMenuItem: NSMenuItem!
    var dailyChatStatusMenuItem: NSMenuItem!
    var axObserverMenuItem: NSMenuItem!

    let monitor = MacNotificationMonitor()
    lazy var quickCapture = QuickCaptureWindowController()
    lazy var prefsWindow = PreferencesWindowController()

    private var lastAlertedHighID: String = ""
    private var unreadCount: Int = 0

    func applicationDidFinishLaunching(_ notification: Notification) {
        setupMainMenu()
        setupStatusBar()
        setupNotifications()
        setupMainWindow()

        prefsWindow.onSaved = { [weak self] in
            self?.reloadServerAndMonitor()
        }
        monitor.onStatusChange = { [weak self] status in
            DispatchQueue.main.async {
                self?.monitorStatusMenuItem?.title = "通知捕获：\(status)"
            }
        }
        DailyChatCollector.shared.onStatusUpdate = { [weak self] status in
            DispatchQueue.main.async {
                self?.dailyChatStatusMenuItem?.title = status
            }
        }
        DailyChatCollector.shared.start()
        if MacVaultPrefs.shared.captureEnabled {
            monitor.start()
        }
    }

    private func setupMainWindow() {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .default()
        config.preferences.javaScriptCanOpenWindowsAutomatically = false
        config.userContentController.add(self, name: "vaultBridge")

        let frame = NSRect(x: 0, y: 0, width: 1360, height: 840)
        window = NSWindow(
            contentRect: frame,
            styleMask: [.titled, .closable, .miniaturizable, .resizable],
            backing: .buffered,
            defer: false
        )
        window.title = "关键信息库 (Notify Vault)"
        window.minSize = NSSize(width: 860, height: 560)
        window.delegate = self
        window.center()
        window.setFrameAutosaveName("NotifyVaultMainWindow")

        webView = WKWebView(frame: frame, configuration: config)
        webView.navigationDelegate = self
        webView.uiDelegate = self
        webView.autoresizingMask = [.width, .height]
        webView.underPageBackgroundColor = .windowBackgroundColor

        window.contentView = webView
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)

        // Clear stale HTTP disk/memory cache on launch (keep cookies & localStorage intact so login persists)
        WKWebsiteDataStore.default().removeData(
            ofTypes: [WKWebsiteDataTypeDiskCache, WKWebsiteDataTypeMemoryCache],
            modifiedSince: Date(timeIntervalSince1970: 0)
        ) { [weak self] in
            guard let self = self else { return }
            let req = URLRequest(url: MacVaultPrefs.shared.serverURL, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 30)
            self.webView.load(req)
        }
    }

    private func setupStatusBar() {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        updateStatusBarBadge(0)

        let menu = NSMenu()
        menu.addItem(withTitle: "打开主窗口", action: #selector(showMainWindow), keyEquivalent: "")
        menu.addItem(withTitle: "快速录入 / 粘贴截图...", action: #selector(openQuickCapture), keyEquivalent: "N")
        menu.addItem(NSMenuItem.separator())

        captureMenuItem = NSMenuItem(title: "自动捕获 Mac 通知", action: #selector(toggleCapture), keyEquivalent: "")
        captureMenuItem.state = MacVaultPrefs.shared.captureEnabled ? .on : .off
        menu.addItem(captureMenuItem)

        monitorStatusMenuItem = NSMenuItem(title: "通知捕获：未开启", action: nil, keyEquivalent: "")
        monitorStatusMenuItem.isEnabled = false
        menu.addItem(monitorStatusMenuItem)

        menu.addItem(NSMenuItem.separator())
        dailyChatStatusMenuItem = NSMenuItem(title: "每日微信/企微：初始化中...", action: nil, keyEquivalent: "")
        dailyChatStatusMenuItem.isEnabled = false
        menu.addItem(dailyChatStatusMenuItem)

        menu.addItem(withTitle: "立即同步今日微信/企微记录", action: #selector(triggerDailyChatSyncNow), keyEquivalent: "")

        axObserverMenuItem = NSMenuItem(title: "辅助功能静默旁观 (补齐免打扰群/己方回复)", action: #selector(toggleAXObserver), keyEquivalent: "")
        axObserverMenuItem.state = MacVaultPrefs.shared.axObserverEnabled ? .on : .off
        menu.addItem(axObserverMenuItem)

        menu.addItem(NSMenuItem.separator())
        menu.addItem(withTitle: "发送测试通知", action: #selector(sendTestDesktopNotification), keyEquivalent: "")
        menu.addItem(withTitle: "偏好设置 (服务器/Token)...", action: #selector(openPreferences), keyEquivalent: ",")
        menu.addItem(withTitle: "在浏览器中打开", action: #selector(openInBrowser), keyEquivalent: "")
        menu.addItem(NSMenuItem.separator())
        menu.addItem(withTitle: "退出 Notify Vault", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")

        statusItem.menu = menu
    }

    private func setupNotifications() {
        guard Bundle.main.bundleIdentifier != nil else { return }
        let center = UNUserNotificationCenter.current()
        center.delegate = self
        center.requestAuthorization(options: [.alert, .sound, .badge]) { _, _ in }
    }

    private func updateStatusBarBadge(_ count: Int) {
        unreadCount = count
        if let button = statusItem?.button {
            if let sym = NSImage(systemSymbolName: count > 0 ? "tray.full.fill" : "tray.fill", accessibilityDescription: "Notify Vault") {
                sym.isTemplate = true
                button.image = sym
                button.imagePosition = count > 0 ? .imageLeading : .imageOnly
                button.title = count > 0 ? " \(count > 99 ? "99+" : "\(count)")" : ""
            } else {
                button.title = count > 0 ? "V \(count > 99 ? "99+" : "\(count)")" : "V"
            }
            button.font = NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .semibold)
        }
        NSApp.dockTile.badgeLabel = count > 0 ? "\(count)" : nil
    }

    // Close window hides to menu bar instead of quitting!
    func windowShouldClose(_ sender: NSWindow) -> Bool {
        sender.orderOut(nil)
        return false
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        return false
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if !flag { showMainWindow() }
        return true
    }

    private func reloadServerAndMonitor() {
        captureMenuItem?.state = MacVaultPrefs.shared.captureEnabled ? .on : .off
        if MacVaultPrefs.shared.captureEnabled {
            monitor.start()
        } else {
            monitor.stop()
            monitorStatusMenuItem?.title = "通知捕获：未开启"
        }
        // Clear stale HTTP disk/memory cache on launch (keep cookies & localStorage intact so login persists)
        WKWebsiteDataStore.default().removeData(
            ofTypes: [WKWebsiteDataTypeDiskCache, WKWebsiteDataTypeMemoryCache],
            modifiedSince: Date(timeIntervalSince1970: 0)
        ) { [weak self] in
            guard let self = self else { return }
            let req = URLRequest(url: MacVaultPrefs.shared.serverURL, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 30)
            self.webView.load(req)
        }
    }

    // MARK: - JS Bridge (receives unread count & high-priority alerts from Web UI)

    func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
        guard message.name == "vaultBridge", let body = message.body as? [String: Any] else { return }
        if let action = body["action"] as? String, action == "test_notification" {
            sendTestDesktopNotification()
            return
        }
        if let unread = body["unread"] as? Int {
            updateStatusBarBadge(unread)
        }
        let alertObj = (body["latest_unread_alert"] as? [String: Any]) ?? (body["latest_unread_high"] as? [String: Any])
        if MacVaultPrefs.shared.alertsEnabled,
           let high = alertObj,
           let highID = high["id"] as? String,
           !highID.isEmpty,
           highID != lastAlertedHighID {
            let isFirstSeen = lastAlertedHighID.isEmpty
            lastAlertedHighID = highID
            if !isFirstSeen {
                let title = (high["title"] as? String) ?? "重要提醒"
                let summary = (high["summary"] as? String) ?? ""
                let group = (high["group_key"] as? String) ?? ""
                let cat = (high["category"] as? String) ?? ""
                postDesktopNotification(
                    title: group.isEmpty ? title : "[\(group)] \(title)",
                    body: summary,
                    userInfo: ["id": highID, "group_key": group, "category": cat]
                )
            }
        }
    }

    @objc private func sendTestDesktopNotification() {
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound, .badge]) { granted, _ in
            DispatchQueue.main.async {
                if granted {
                    self.postDesktopNotification(
                        title: "Notify Vault 通知已开启",
                        body: "新取件码、AI 等决策及高优先消息将实时弹窗提醒你。"
                    )
                } else {
                    let alert = NSAlert()
                    alert.messageText = "未获得系统通知权限"
                    alert.informativeText = "请前往 macOS「系统设置 → 通知 → 关键信息库」中开启「允许通知」。"
                    alert.runModal()
                }
            }
        }
    }

    private func postDesktopNotification(title: String, body: String, userInfo: [AnyHashable: Any] = [:]) {
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        content.sound = .default
        content.userInfo = userInfo
        let req = UNNotificationRequest(identifier: UUID().uuidString, content: content, trigger: nil)
        UNUserNotificationCenter.current().add(req, withCompletionHandler: nil)
    }

    func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        willPresent notification: UNNotification,
        withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void
    ) {
        completionHandler([.banner, .sound, .badge])
    }

    func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        didReceive response: UNNotificationResponse,
        withCompletionHandler completionHandler: @escaping () -> Void
    ) {
        showMainWindow()
        let info = response.notification.request.content.userInfo
        let groupKey = (info["group_key"] as? String) ?? ""
        let category = (info["category"] as? String) ?? ""
        if !groupKey.isEmpty || !category.isEmpty,
           let payloadData = try? JSONSerialization.data(withJSONObject: ["group_key": groupKey, "category": category]),
           let json = String(data: payloadData, encoding: .utf8) {
            webView.evaluateJavaScript("window.openVaultTarget && window.openVaultTarget(\(json))", completionHandler: nil)
        }
        completionHandler()
    }

    // MARK: - Menu Actions

    private func setupMainMenu() {
        let mainMenu = NSMenu()

        let appMenuItem = NSMenuItem()
        mainMenu.addItem(appMenuItem)
        let appMenu = NSMenu()
        appMenu.addItem(withTitle: "偏好设置...", action: #selector(openPreferences), keyEquivalent: ",")
        appMenu.addItem(withTitle: "快速录入...", action: #selector(openQuickCapture), keyEquivalent: "N")
        appMenu.addItem(withTitle: "刷新页面", action: #selector(reloadPage), keyEquivalent: "r")
        appMenu.addItem(NSMenuItem.separator())
        appMenu.addItem(withTitle: "退出", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        appMenuItem.submenu = appMenu

        let editMenuItem = NSMenuItem()
        mainMenu.addItem(editMenuItem)
        let editMenu = NSMenu(title: "编辑")
        editMenu.addItem(withTitle: "撤销", action: Selector(("undo:")), keyEquivalent: "z")
        editMenu.addItem(withTitle: "重做", action: Selector(("redo:")), keyEquivalent: "Z")
        editMenu.addItem(NSMenuItem.separator())
        editMenu.addItem(withTitle: "剪切", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        editMenu.addItem(withTitle: "拷贝", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        editMenu.addItem(withTitle: "粘贴", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        editMenu.addItem(withTitle: "全选", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        editMenuItem.submenu = editMenu

        let windowMenuItem = NSMenuItem()
        mainMenu.addItem(windowMenuItem)
        let windowMenu = NSMenu(title: "窗口")
        windowMenu.addItem(withTitle: "隐藏到菜单栏", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")
        windowMenu.addItem(withTitle: "最小化", action: #selector(NSWindow.performMiniaturize(_:)), keyEquivalent: "m")
        windowMenuItem.submenu = windowMenu

        NSApp.mainMenu = mainMenu
    }

    @objc private func showMainWindow() {
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    @objc private func reloadPage() {
        webView.reloadFromOrigin()
    }

    @objc private func openPreferences() {
        prefsWindow.present()
    }

    @objc private func openQuickCapture() {
        quickCapture.present()
    }

    @objc private func toggleCapture() {
        MacVaultPrefs.shared.captureEnabled.toggle()
        captureMenuItem.state = MacVaultPrefs.shared.captureEnabled ? .on : .off
        if MacVaultPrefs.shared.captureEnabled {
            if MacVaultPrefs.shared.vaultToken.isEmpty {
                prefsWindow.present()
            } else {
                monitor.start()
            }
        } else {
            monitor.stop()
            monitorStatusMenuItem.title = "通知捕获：未开启"
        }
    }

    @objc private func triggerDailyChatSyncNow() {
        DailyChatCollector.shared.syncNow { [weak self] ok, msg in
            self?.postDesktopNotification(
                title: ok ? "微信 / 企微每日同步完成" : "微信 / 企微同步提示",
                body: msg
            )
        }
    }

    @objc private func toggleAXObserver() {
        if MacVaultPrefs.shared.axObserverEnabled && !DailyChatCollector.isAccessibilityTrusted(prompt: false) {
            _ = DailyChatCollector.isAccessibilityTrusted(prompt: true)
            if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") {
                NSWorkspace.shared.open(url)
            }
            postDesktopNotification(
                title: "请重新授权辅助功能",
                body: "在「系统设置 → 隐私与安全性 → 辅助功能」中先关闭再重新开启 VaultClient，3 秒内自动恢复双轨旁观。"
            )
            DailyChatCollector.shared.emitStatus()
            return
        }
        let next = !MacVaultPrefs.shared.axObserverEnabled
        MacVaultPrefs.shared.axObserverEnabled = next
        axObserverMenuItem?.state = next ? .on : .off
        if next && !DailyChatCollector.isAccessibilityTrusted(prompt: true) {
            if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") {
                NSWorkspace.shared.open(url)
            }
            postDesktopNotification(
                title: "请授权辅助功能",
                body: "在「系统设置 → 隐私与安全性 → 辅助功能」勾选 VaultClient 即可静默旁观微信/企微对话。"
            )
        }
        DailyChatCollector.shared.refreshConfig()
    }

    @objc private func openInBrowser() {
        NSWorkspace.shared.open(MacVaultPrefs.shared.serverURL)
    }

    // Open external links in default system browser
    func webView(
        _ webView: WKWebView,
        decidePolicyFor navigationAction: WKNavigationAction,
        decisionHandler: @escaping (WKNavigationActionPolicy) -> Void
    ) {
        if let url = navigationAction.request.url,
           let targetHost = url.host,
           let baseHost = MacVaultPrefs.shared.serverURL.host,
           targetHost != baseHost,
           (url.scheme == "http" || url.scheme == "https") {
            NSWorkspace.shared.open(url)
            decisionHandler(.cancel)
            return
        }
        decisionHandler(.allow)
    }

    // Support target="_blank" external links in default system browser
    func webView(
        _ webView: WKWebView,
        createWebViewWith configuration: WKWebViewConfiguration,
        for navigationAction: WKNavigationAction,
        windowFeatures: WKWindowFeatures
    ) -> WKWebView? {
        if let url = navigationAction.request.url {
            NSWorkspace.shared.open(url)
        }
        return nil
    }

    // Native confirm() dialog so Web UI delete/reset actions work properly in WKWebView
    func webView(
        _ webView: WKWebView,
        runJavaScriptConfirmPanelWithMessage message: String,
        initiatedByFrame frame: WKFrameInfo,
        completionHandler: @escaping (Bool) -> Void
    ) {
        let alert = NSAlert()
        alert.messageText = "请确认"
        alert.informativeText = message
        alert.alertStyle = .warning
        alert.addButton(withTitle: "确认")
        alert.addButton(withTitle: "取消")
        alert.beginSheetModal(for: window) { response in
            completionHandler(response == .alertFirstButtonReturn)
        }
    }

    func webView(
        _ webView: WKWebView,
        runJavaScriptAlertPanelWithMessage message: String,
        initiatedByFrame frame: WKFrameInfo,
        completionHandler: @escaping () -> Void
    ) {
        let alert = NSAlert()
        alert.messageText = "提示"
        alert.informativeText = message
        alert.addButton(withTitle: "好")
        alert.beginSheetModal(for: window) { _ in
            completionHandler()
        }
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        let html = """
        <html><body style="font-family:-apple-system,sans-serif;display:flex;align-items:center;justify-content:center;height:100vh;margin:0;background:#f5f5f5;color:#222;text-align:center">
        <div><h2 style="margin-bottom:8px">无法连接到 Notify Vault 服务器</h2>
        <p style="color:#666;font-size:13px;max-width:420px">\(error.localizedDescription)</p>
        <p style="margin-top:16px"><button onclick="location.reload()" style="padding:8px 18px;border-radius:8px;border:none;background:#07c160;color:#fff;font-size:14px;cursor:pointer">重新连接</button></p></div>
        </body></html>
        """
        webView.loadHTMLString(html, baseURL: nil)
    }

    func webView(
        _ webView: WKWebView,
        runOpenPanelWith parameters: WKOpenPanelParameters,
        initiatedByFrame frame: WKFrameInfo,
        completionHandler: @escaping ([URL]?) -> Void
    ) {
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = parameters.allowsMultipleSelection
        panel.canChooseDirectories = false
        panel.canChooseFiles = true
        panel.beginSheetModal(for: window) { response in
            completionHandler(response == .OK ? panel.urls : nil)
        }
    }
}

let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
app.setActivationPolicy(.regular)
app.run()
