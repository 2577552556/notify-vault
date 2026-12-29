import ApplicationServices
import Cocoa
import Foundation

// MARK: - Daily Chat Buffer Model

struct BufferedChatMessage: Codable {
    let dayKey: String      // YYYY-MM-DD
    let app: String         // "微信" | "企业微信"
    let chatName: String    // 群名或联系人
    let sender: String      // 发言人（私聊可与 chatName 相同）
    let text: String        // 清洗后的正文
    let time: String        // HH:mm
    let track: String       // "notif" | "ax"
    let fingerprint: String // 去重键
}

struct DailyChatConversationBatch {
    let dayKey: String
    let app: String
    let chatName: String
    let messages: [BufferedChatMessage]
}

// MARK: - Dual-Track Silent Daily Chat Collector (WeChat + WeCom)

final class DailyChatCollector {
    static let shared = DailyChatCollector()

    static let wechatBundleID = "com.tencent.xinwechat"
    static let wecomBundleID = "com.tencent.weworkmac"

    private let queue = DispatchQueue(label: "com.notifyvault.mac.dailychat")
    private let bufferURL: URL
    private var buffer: [BufferedChatMessage] = []
    private var seenFingerprints: Set<String> = []

    private var axTimer: Timer?
    private var scheduleTimer: Timer?
    private var isSyncing = false

    var onStatusUpdate: ((String) -> Void)?

    private static let dayFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd"
        f.locale = Locale(identifier: "en_US_POSIX")
        return f
    }()

    private static let timeFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "HH:mm"
        f.locale = Locale(identifier: "en_US_POSIX")
        return f
    }()

    // Common WeChat / WeCom chrome labels to ignore when reading AX tree
    private static let axNoiseLabels: Set<String> = [
        "微信", "企业微信", "搜索", "发送", "发送(S)", "语音", "表情", "文件", "截图", "聊天记录",
        "聊天文件", "视频通话", "语音通话", "通讯录", "收藏", "朋友圈", "看一看", "搜一搜", "小程序",
        "视频号", "消息", "工作台", "文档", "日程", "邮件", "会议", "微盘", "汇报", "审批", "打卡",
        "已读", "未读", "全部已读", "消息免打扰", "置顶聊天", "折叠置顶聊天", "折叠的聊天", "折叠的群聊",
        "关闭", "最小化", "全屏", "缩放", "更多", "设置", "锁定", "手机", "置顶", "隐藏",
        "图片", "语音消息", "撤回", "引用", "转发", "多选", "删除", "复制", "翻译", "搜狗",
    ]

    private init() {
        let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSTemporaryDirectory())
        let dir = appSupport.appendingPathComponent("NotifyVault", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        self.bufferURL = dir.appendingPathComponent("daily_chat_buffer.json")
        loadBufferFromDisk()
    }

    // MARK: - Lifecycle

    func start() {
        stop()
        startScheduleTimer()
        if MacVaultPrefs.shared.axObserverEnabled {
            startAccessibilityTimer()
        }
        NSWorkspace.shared.notificationCenter.addObserver(
            self,
            selector: #selector(handleSystemWake),
            name: NSWorkspace.didWakeNotification,
            object: nil
        )
        NSWorkspace.shared.notificationCenter.addObserver(
            self,
            selector: #selector(handleAppActivated(_:)),
            name: NSWorkspace.didActivateApplicationNotification,
            object: nil
        )
        emitStatus()
        // Check if yesterday's buffer needs catch-up sync after sleep
        checkScheduledSyncIfDue()
    }

    func stop() {
        axTimer?.invalidate()
        axTimer = nil
        scheduleTimer?.invalidate()
        scheduleTimer = nil
        NSWorkspace.shared.notificationCenter.removeObserver(self)
    }

    func refreshConfig() {
        axTimer?.invalidate()
        axTimer = nil
        if MacVaultPrefs.shared.axObserverEnabled {
            startAccessibilityTimer()
        }
        emitStatus()
    }

    static func isChatBundleID(_ bundleID: String) -> String? {
        let low = bundleID.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if low == wechatBundleID || low.contains("xinwechat") { return "微信" }
        if low == wecomBundleID || low.contains("wework") { return "企业微信" }
        return nil
    }

    static func isAccessibilityTrusted(prompt: Bool = false) -> Bool {
        let opts = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: prompt] as CFDictionary
        return AXIsProcessTrustedWithOptions(opts)
    }

    // MARK: - Track 1: Passive Notification Buffer (WeChat / WeCom)

    func ingestFromNotification(app: String, title: String, subtitle: String, body: String, date: Date = Date()) {
        let chatName = cleanLine(title)
        let rawBody = cleanLine([subtitle, body].filter { !$0.isEmpty }.joined(separator: "\n"))
        guard !rawBody.isEmpty else { return }

        // Parse "发言人: 内容" pattern for group chat notifications
        var sender = chatName
        var messageText = rawBody
        if let colonRange = rawBody.range(of: ": ") ?? rawBody.range(of: "：") {
            let prefix = String(rawBody[..<colonRange.lowerBound]).trimmingCharacters(in: .whitespacesAndNewlines)
            let rest = String(rawBody[colonRange.upperBound...]).trimmingCharacters(in: .whitespacesAndNewlines)
            if !prefix.isEmpty && prefix.count <= 24 && !rest.isEmpty && !prefix.contains("\n") {
                sender = prefix
                messageText = rest
            }
        }

        let effectiveChat = chatName.isEmpty ? app : chatName
        appendMessage(app: app, chatName: effectiveChat, sender: sender, text: messageText, track: "notif", date: date)
    }

    // MARK: - Track 2: Passive macOS Accessibility Read-Only Observer

    private var lastKnownAXTrust: Bool?

    private func startAccessibilityTimer() {
        axTimer = Timer.scheduledTimer(withTimeInterval: 3.0, repeats: true) { [weak self] _ in
            self?.sampleFrontmostChatWindow()
        }
    }

    @objc private func handleAppActivated(_ note: Notification) {
        guard MacVaultPrefs.shared.axObserverEnabled else { return }
        guard let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication,
              let bid = app.bundleIdentifier,
              Self.isChatBundleID(bid) != nil else {
            return
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { [weak self] in
            self?.sampleFrontmostChatWindow()
        }
    }

    private func sampleFrontmostChatWindow() {
        guard MacVaultPrefs.shared.axObserverEnabled else { return }
        let trusted = Self.isAccessibilityTrusted(prompt: false)
        if lastKnownAXTrust != trusted {
            lastKnownAXTrust = trusted
            emitStatus()
        }
        guard trusted else { return }
        guard let front = NSWorkspace.shared.frontmostApplication,
              let bid = front.bundleIdentifier,
              let appName = Self.isChatBundleID(bid) else {
            return
        }

        let pid = front.processIdentifier
        queue.async { [weak self] in
            self?.readVisibleChatAX(pid: pid, appName: appName)
        }
    }

    private func resolveChatWindow(appEl: AXUIElement) -> AXUIElement? {
        var winRef: CFTypeRef?
        if AXUIElementCopyAttributeValue(appEl, kAXFocusedWindowAttribute as CFString, &winRef) == .success,
           let winObj = winRef {
            return (winObj as! AXUIElement)
        }
        if AXUIElementCopyAttributeValue(appEl, kAXMainWindowAttribute as CFString, &winRef) == .success,
           let winObj = winRef {
            return (winObj as! AXUIElement)
        }
        var winsRef: CFTypeRef?
        if AXUIElementCopyAttributeValue(appEl, kAXWindowsAttribute as CFString, &winsRef) == .success,
           let wins = winsRef as? [AXUIElement], let first = wins.first {
            return first
        }
        return nil
    }

    private func readVisibleChatAX(pid: pid_t, appName: String) {
        let appEl = AXUIElementCreateApplication(pid)
        guard let winEl = resolveChatWindow(appEl: appEl) else { return }

        var winTitleRef: CFTypeRef?
        var chatTitle = ""
        if AXUIElementCopyAttributeValue(winEl, kAXTitleAttribute as CFString, &winTitleRef) == .success,
           let t = winTitleRef as? String {
            let trimmed = cleanLine(t)
            if !trimmed.isEmpty && trimmed != appName && !Self.axNoiseLabels.contains(trimmed) {
                chatTitle = trimmed
            }
        }

        var collectedTexts: [String] = []
        var visited = 0
        collectAXTexts(element: winEl, depth: 0, maxDepth: 16, maxNodes: 900, visited: &visited, output: &collectedTexts)

        guard !collectedTexts.isEmpty else { return }

        // If window title was generic ("微信"/"企业微信"), use a clear bucket name
        if chatTitle.isEmpty {
            chatTitle = "\(appName) 窗口记录"
        }

        let now = Date()
        let prevCount = buffer.count
        for line in collectedTexts {
            appendMessageLocked(
                app: appName,
                chatName: chatTitle,
                sender: chatTitle,
                text: line,
                track: "ax",
                date: now
            )
        }
        if buffer.count != prevCount {
            saveBufferToDiskLocked()
            DispatchQueue.main.async { [weak self] in self?.emitStatus() }
        }
    }

    private func collectAXTexts(
        element: AXUIElement,
        depth: Int,
        maxDepth: Int,
        maxNodes: Int,
        visited: inout Int,
        output: inout [String]
    ) {
        guard depth <= maxDepth, visited < maxNodes else { return }
        visited += 1

        var roleRef: CFTypeRef?
        let role = (AXUIElementCopyAttributeValue(element, kAXRoleAttribute as CFString, &roleRef) == .success)
            ? (roleRef as? String ?? "")
            : ""

        let textRoles: Set<String> = [
            kAXStaticTextRole as String,
            kAXTextAreaRole as String,
            "AXCell",
            "AXRow",
            "AXGroup",
            "AXLink",
            "AXWebArea",
        ]
        if textRoles.contains(role) || role == (kAXButtonRole as String) {
            let attrs: [CFString] = [
                kAXValueAttribute as CFString,
                kAXTitleAttribute as CFString,
                kAXDescriptionAttribute as CFString,
            ]
            for attr in attrs {
                var valRef: CFTypeRef?
                if AXUIElementCopyAttributeValue(element, attr, &valRef) == .success,
                   let raw = valRef as? String {
                    let lines = raw.components(separatedBy: .newlines)
                    for part in lines {
                        let cleaned = cleanLine(part)
                        let minLen = (role == (kAXButtonRole as String)) ? 6 : 2
                        if cleaned.count >= minLen && isUsefulChatLine(cleaned) && !output.contains(cleaned) {
                            output.append(cleaned)
                        }
                    }
                }
            }
        }

        var childrenRef: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, kAXChildrenAttribute as CFString, &childrenRef) == .success,
              let children = childrenRef as? [AXUIElement] else {
            return
        }

        for child in children {
            if visited >= maxNodes { break }
            collectAXTexts(element: child, depth: depth + 1, maxDepth: maxDepth, maxNodes: maxNodes, visited: &visited, output: &output)
        }
    }

    private func isUsefulChatLine(_ text: String) -> Bool {
        guard text.count >= 2 && text.count <= 1200 else { return false }
        if Self.axNoiseLabels.contains(text) { return false }
        // Skip pure time markers like "16:45", "昨天 12:30", "星期一"
        if text.range(of: #"^(昨天|今天|星期[一二三四五六日天]|\d{1,2}:\d{2}|\d{4}[/-]\d{1,2}[/-]\d{1,2})(\s+\d{1,2}:\d{2})?$"#, options: .regularExpression) != nil {
            return false
        }
        // Skip pure unread badge numbers
        if text.allSatisfy({ $0.isNumber }) && text.count <= 3 { return false }
        return true
    }

    // MARK: - Buffer Storage & Deduplication

    private func appendMessage(app: String, chatName: String, sender: String, text: String, track: String, date: Date) {
        queue.async { [weak self] in
            guard let self = self else { return }
            self.appendMessageLocked(app: app, chatName: chatName, sender: sender, text: text, track: track, date: date)
            self.saveBufferToDiskLocked()
            DispatchQueue.main.async { self.emitStatus() }
        }
    }

    private func appendMessageLocked(app: String, chatName: String, sender: String, text: String, track: String, date: Date) {
        let cleanedChat = cleanLine(chatName)
        let cleanedText = cleanLine(text)
        guard !cleanedText.isEmpty else { return }

        // Respect user's chat blacklist (mute/skip noisy chats)
        let blacklist = MacVaultPrefs.shared.chatBlacklistSet
        if blacklist.contains(cleanedChat.lowercased()) { return }

        let dayKey = Self.dayFormatter.string(from: date)
        let timeStr = Self.timeFormatter.string(from: date)
        let normText = cleanedText.replacingOccurrences(of: #"\s+"#, with: "", options: .regularExpression).lowercased()
        let fp = "\(dayKey)|\(app)|\(cleanedChat.lowercased())|\(normText)"

        guard !seenFingerprints.contains(fp) else { return }
        seenFingerprints.insert(fp)

        let msg = BufferedChatMessage(
            dayKey: dayKey,
            app: app,
            chatName: cleanedChat,
            sender: cleanLine(sender),
            text: cleanedText,
            time: timeStr,
            track: track,
            fingerprint: fp
        )
        buffer.append(msg)
        // Safety cap: keep at most 4000 buffered messages locally
        if buffer.count > 4000 {
            buffer.removeFirst(buffer.count - 4000)
        }
    }

    private func loadBufferFromDisk() {
        queue.sync {
            guard let data = try? Data(contentsOf: bufferURL),
                  let items = try? JSONDecoder().decode([BufferedChatMessage].self, from: data) else {
                return
            }
            self.buffer = items
            self.seenFingerprints = Set(items.map(\.fingerprint))
        }
    }

    private func saveBufferToDiskLocked() {
        guard let data = try? JSONEncoder().encode(buffer) else { return }
        try? data.write(to: bufferURL, options: .atomic)
    }

    // MARK: - Daily Scheduled Sync (Once Per Day + Wake Catch-up)

    private func startScheduleTimer() {
        scheduleTimer = Timer.scheduledTimer(withTimeInterval: 300.0, repeats: true) { [weak self] _ in
            self?.checkScheduledSyncIfDue()
        }
    }

    @objc private func handleSystemWake() {
        checkScheduledSyncIfDue()
    }

    func checkScheduledSyncIfDue() {
        guard MacVaultPrefs.shared.dailyChatSyncEnabled else { return }
        let now = Date()
        let today = Self.dayFormatter.string(from: now)

        var hasPriorDayItems = false
        var hasTodayItems = false
        queue.sync {
            hasPriorDayItems = buffer.contains(where: { $0.dayKey < today })
            hasTodayItems = buffer.contains(where: { $0.dayKey == today })
        }

        // 1. If Mac slept past yesterday's sync time, catch up previous days immediately
        if hasPriorDayItems {
            syncNow(onlyBeforeDay: today, completion: nil)
            return
        }

        // 2. Otherwise check if today's scheduled time (e.g. 22:00) has passed and today hasn't synced yet
        guard hasTodayItems, MacVaultPrefs.shared.lastDailyChatSyncDay != today else { return }
        let (targetH, targetM) = parseSyncTime(MacVaultPrefs.shared.dailyChatSyncTime)
        let comps = Calendar.current.dateComponents([.hour, .minute], from: now)
        let curMin = (comps.hour ?? 0) * 60 + (comps.minute ?? 0)
        let targetMin = targetH * 60 + targetM
        if curMin >= targetMin {
            syncNow(onlyBeforeDay: nil) { ok, _ in
                if ok {
                    MacVaultPrefs.shared.lastDailyChatSyncDay = today
                }
            }
        }
    }

    func syncNow(onlyBeforeDay: String? = nil, completion: ((Bool, String) -> Void)? = nil) {
        let token = MacVaultPrefs.shared.vaultToken
        guard !token.isEmpty else {
            let msg = "未配置 VAULT_TOKEN，无法同步"
            DispatchQueue.main.async {
                self.onStatusUpdate?(msg)
                completion?(false, msg)
            }
            return
        }

        queue.async { [weak self] in
            guard let self = self else { return }
            guard !self.isSyncing else {
                DispatchQueue.main.async { completion?(false, "正在同步中...") }
                return
            }

            let targetMessages: [BufferedChatMessage]
            if let cutoff = onlyBeforeDay {
                targetMessages = self.buffer.filter { $0.dayKey < cutoff }
            } else {
                targetMessages = self.buffer
            }

            guard !targetMessages.isEmpty else {
                let msg = "今日暂无待同步的微信/企微记录"
                DispatchQueue.main.async {
                    self.emitStatus()
                    completion?(true, msg)
                }
                return
            }

            self.isSyncing = true
            let batches = self.groupIntoBatches(targetMessages)
            let base = MacVaultPrefs.shared.serverURL.absoluteString.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
            guard let url = URL(string: "\(base)/api/ingest?source=chat_digest&async=1") else {
                self.isSyncing = false
                return
            }

            let group = DispatchGroup()
            var succeededFingerprints = Set<String>()
            var okCount = 0
            var failCount = 0
            let lock = NSLock()

            for batch in batches {
                group.enter()
                let lines = batch.messages.map { m -> String in
                    if !m.sender.isEmpty && m.sender != batch.chatName {
                        return "[\(m.time)] \(m.sender): \(m.text)"
                    }
                    return "[\(m.time)] \(m.text)"
                }
                let transcript = """
                [\(batch.dayKey) \(batch.app) 每日聊天汇总 · \(batch.chatName)（共 \(batch.messages.count) 条）]
                \(lines.joined(separator: "\n"))
                """

                var req = URLRequest(url: url, timeoutInterval: 30)
                req.httpMethod = "POST"
                req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
                req.setValue("application/json", forHTTPHeaderField: "Content-Type")
                let payload: [String: Any] = [
                    "source": "chat_digest",
                    "app": batch.app,
                    "sender": batch.chatName,
                    "title": "\(batch.dayKey) \(batch.chatName) 聊天汇总",
                    "content": transcript,
                    "received_at": "\(batch.dayKey) \(batch.messages.last?.time ?? "22:00"):00",
                    "async": true,
                ]
                req.httpBody = try? JSONSerialization.data(withJSONObject: payload)

                URLSession.shared.dataTask(with: req) { _, resp, err in
                    defer { group.leave() }
                    let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
                    lock.lock()
                    if err == nil && (200..<300).contains(code) {
                        okCount += 1
                        for m in batch.messages { succeededFingerprints.insert(m.fingerprint) }
                    } else {
                        failCount += 1
                    }
                    lock.unlock()
                }.resume()
            }

            group.notify(queue: self.queue) {
                if !succeededFingerprints.isEmpty {
                    self.buffer.removeAll { succeededFingerprints.contains($0.fingerprint) }
                    self.saveBufferToDiskLocked()
                }
                self.isSyncing = false
                let summary = failCount == 0
                    ? "已同步 \(okCount) 个会话（\(succeededFingerprints.count) 条消息）"
                    : "同步完成：成功 \(okCount) 个，失败 \(failCount) 个（失败项已保留重试）"
                DispatchQueue.main.async {
                    self.emitStatus()
                    completion?(failCount == 0, summary)
                }
            }
        }
    }

    private func groupIntoBatches(_ msgs: [BufferedChatMessage]) -> [DailyChatConversationBatch] {
        var map: [String: [BufferedChatMessage]] = [:]
        var order: [String] = []
        for m in msgs {
            let key = "\(m.dayKey)||\(m.app)||\(m.chatName)"
            if map[key] == nil { order.append(key) }
            map[key, default: []].append(m)
        }
        return order.compactMap { key in
            guard let list = map[key], let first = list.first else { return nil }
            return DailyChatConversationBatch(dayKey: first.dayKey, app: first.app, chatName: first.chatName, messages: list)
        }
    }

    private func parseSyncTime(_ raw: String) -> (Int, Int) {
        let parts = raw.split(separator: ":").compactMap { Int($0.trimmingCharacters(in: .whitespaces)) }
        let h = parts.count >= 1 ? max(0, min(23, parts[0])) : 22
        let m = parts.count >= 2 ? max(0, min(59, parts[1])) : 0
        return (h, m)
    }

    private func cleanLine(_ s: String) -> String {
        s.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    func emitStatus() {
        var count = 0
        queue.sync { count = buffer.count }
        let timeStr = MacVaultPrefs.shared.dailyChatSyncTime
        let axEnabled = MacVaultPrefs.shared.axObserverEnabled
        let axTrusted = Self.isAccessibilityTrusted(prompt: false)
        let mode: String
        if axEnabled && axTrusted {
            mode = "双轨已就绪"
        } else if axEnabled && !axTrusted {
            mode = "需重授辅助功能"
        } else {
            mode = "仅通知轨"
        }
        let text = "每日微信/企微(\(mode))：已缓冲 \(count) 条 · \(timeStr) 同步"
        DispatchQueue.main.async { [weak self] in
            self?.onStatusUpdate?(text)
        }
    }
}
