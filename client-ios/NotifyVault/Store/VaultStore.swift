import Foundation
import SwiftUI

@MainActor
public final class VaultStore: ObservableObject {
    // MARK: - Auth & Session State
    @Published public var isAuthenticated = false
    @Published public var isBooting = true
    @Published public var isLocked = false
    @Published public var serverURL: String
    @Published public var username: String
    @Published public var modelName: String = ""
    @Published public var biometricLockEnabled: Bool {
        didSet { creds.biometricLockEnabled = biometricLockEnabled }
    }

    // MARK: - Data State (Server-side Groups + Per-group Paginated Items + Action Hub)
    @Published public var groups: [ConversationGroup] = []
    @Published public var allGroup: ConversationGroup = ConversationGroup.makeAllGroup(from: [])
    @Published public var itemsByGroup: [String: [VaultItem]] = [:]
    @Published public var hasMoreByGroup: [String: Bool] = [:]
    @Published public var loadingGroupKeys: Set<String> = []
    @Published public var stats: VaultStats?
    @Published public var todos: [TodoEntry] = []
    @Published public var pickupCodes: [CodeEntry] = []
    @Published public var orderCodes: [CodeEntry] = []
    @Published public var codes: [CodeEntry] = []
    @Published public var decisions: [DecisionEntry] = []
    @Published public var schedules: [ScheduleEntry] = []
    @Published public var pendingQueueCount: Int = 0
    @Published public var filter = VaultFilter()
    @Published public var isLoadingGroups = false
    @Published public var hasNewServerUpdates = false
    @Published public var errorBanner: String?

    // MARK: - Chat State (Server-persisted + SSE Streaming)
    @Published public var dialogByGroup: [String: [ChatMessage]] = [:]
    @Published public var sendingChatGroups: Set<String> = []

    // MARK: - Digest State
    @Published public var digestDate: Date = Date()
    @Published public var digestMarkdown: String = ""
    @Published public var isLoadingDigest = false

    // MARK: - Image Memory Cache
    private var imageCache: [String: Data] = [:]

    private let api = VaultAPIClient()
    private let creds = VaultCredentialsStore.shared
    private let cache = VaultOfflineCache.shared
    private var pollTask: Task<Void, Never>?
    private var lastStatsSignature: String = ""
    private var lastBackgroundDate: Date?

    public init() {
        self.serverURL = creds.serverURL
        self.username = creds.username
        self.biometricLockEnabled = creds.biometricLockEnabled
        self.pendingQueueCount = cache.loadPendingQueue().count

        // Hydrate cached data immediately for instant cold start
        if let cachedStats = cache.loadStats() {
            self.stats = cachedStats
            self.lastStatsSignature = cachedStats.signature
        }
        if let cachedGroups = cache.loadGroups() {
            applyGroupsResponse(cachedGroups)
        }
        self.todos = cache.loadTodos()
        if let cs = cache.loadCodesAndSchedules() {
            self.codes = cs.codes
            self.schedules = cs.schedules
        }

        if creds.biometricLockEnabled && creds.sessionToken != nil {
            self.isLocked = true
        }
    }

    public var unreadBadgeCount: Int {
        stats?.unreadUseful ?? allGroup.unreadCount
    }

    public var pendingTodoBadgeCount: Int {
        stats?.pendingTodos ?? todos.filter { !$0.completed }.count
    }

    public var currentSessionToken: String? {
        creds.sessionToken
    }

    // MARK: - Boot & Lifecycle

    public func boot() async {
        isBooting = true
        defer { isBooting = false }

        let savedURL = creds.serverURL
        guard !savedURL.isEmpty else {
            isAuthenticated = false
            isLocked = false
            return
        }
        serverURL = savedURL

        if let token = creds.sessionToken, !token.isEmpty {
            // If we have cached content, show app immediately while refreshing in background
            if stats != nil || !groups.isEmpty {
                isAuthenticated = true
                isBooting = false
            }
            do {
                let info = try await api.checkAuth(baseURL: savedURL, token: token)
                username = info.username
                modelName = info.model ?? ""
                isAuthenticated = true
                startPolling()
                await flushPendingIngests()
                await refreshAll()
                return
            } catch let err as VaultAPIError where err.isUnauthorized {
                // Fall through to silent re-login if remembered
            } catch {
                isAuthenticated = true
                errorBanner = "离线缓存模式：\(errDescription(error))"
                startPolling()
                return
            }
        }

        if creds.rememberPassword,
           !creds.username.isEmpty,
           let savedPassword = creds.password,
           !savedPassword.isEmpty {
            let ok = await performSilentLogin(url: savedURL, user: creds.username, pass: savedPassword)
            if ok { return }
        }

        isAuthenticated = false
        isLocked = false
    }

    private func performSilentLogin(url: String, user: String, pass: String) async -> Bool {
        do {
            let res = try await api.login(baseURL: url, username: user, password: pass)
            creds.sessionToken = res.sessionToken
            username = res.username
            isAuthenticated = true
            startPolling()
            await flushPendingIngests()
            await refreshAll()
            return true
        } catch {
            return false
        }
    }

    public func handleScenePhase(_ phase: ScenePhase) {
        switch phase {
        case .active:
            pendingQueueCount = cache.loadPendingQueue().count
            if isAuthenticated {
                if biometricLockEnabled, let bg = lastBackgroundDate, Date().timeIntervalSince(bg) >= 5 {
                    isLocked = true
                }
                lastBackgroundDate = nil
                startPolling()
                Task {
                    await flushPendingIngests()
                    await silentPollOnce()
                }
            }
        case .background:
            lastBackgroundDate = Date()
            stopPolling()
        case .inactive:
            break
        @unknown default:
            break
        }
    }

    public func unlockWithBiometrics() async {
        let ok = await BiometricAuth.authenticate()
        if ok {
            isLocked = false
        }
    }

    // MARK: - Authentication Actions

    public func testServerConnection(_ rawURL: String) async throws -> HealthResponse {
        let normalized = VaultCredentialsStore.normalizeServerURL(rawURL)
        return try await api.checkHealth(baseURL: normalized)
    }

    public func login(
        rawServerURL: String,
        username: String,
        password: String,
        rememberPassword: Bool
    ) async throws {
        let normalized = VaultCredentialsStore.normalizeServerURL(rawServerURL)
        guard !normalized.isEmpty else { throw VaultAPIError.invalidServerURL }
        let res = try await api.login(baseURL: normalized, username: username, password: password)

        creds.serverURL = normalized
        creds.username = res.username
        creds.rememberPassword = rememberPassword
        creds.password = rememberPassword ? password : nil
        creds.sessionToken = res.sessionToken

        self.serverURL = normalized
        self.username = res.username
        self.isAuthenticated = true
        self.isLocked = false
        self.errorBanner = nil

        if let info = try? await api.checkAuth(baseURL: normalized, token: res.sessionToken) {
            self.modelName = info.model ?? ""
        }

        startPolling()
        await flushPendingIngests()
        await refreshAll()
    }

    public func logout() async {
        stopPolling()
        let url = serverURL
        let token = creds.sessionToken
        creds.clearSession(keepSavedCredentials: false)
        cache.clearAll()
        isAuthenticated = false
        isLocked = false
        groups = []
        itemsByGroup = [:]
        hasMoreByGroup = [:]
        allGroup = ConversationGroup.makeAllGroup(from: [])
        stats = nil
        todos = []
        codes = []
        schedules = []
        dialogByGroup = [:]
        digestMarkdown = ""
        imageCache = [:]
        errorBanner = nil
        await api.logout(baseURL: url, token: token)
    }

    public func changePassword(currentPassword: String, newPassword: String) async throws -> String {
        let token = try requireToken()
        let res = try await api.changePassword(
            baseURL: serverURL,
            token: token,
            currentPassword: currentPassword,
            newPassword: newPassword
        )
        creds.sessionToken = res.sessionToken
        if creds.rememberPassword {
            creds.password = newPassword
        }
        return res.message
    }

    public func saveVaultToken(_ token: String) {
        creds.vaultToken = token.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    public var savedVaultToken: String {
        creds.vaultToken ?? ""
    }

    // MARK: - Data Refresh, Groups & Pagination

    public func refreshAll() async {
        hasNewServerUpdates = false
        await withTaskGroup(of: Void.self) { group in
            group.addTask { await self.loadStats() }
            group.addTask { await self.loadGroups() }
            group.addTask { await self.loadActionHub() }
        }
        updateWidgetSnapshot()
    }

    public func loadStats() async {
        guard let token = creds.sessionToken, !serverURL.isEmpty else { return }
        do {
            let st = try await api.fetchStats(baseURL: serverURL, token: token)
            stats = st
            lastStatsSignature = st.signature
            cache.saveStats(st)
            errorBanner = nil
        } catch {
            await handleAPIError(error)
        }
    }

    public func loadGroups() async {
        guard let token = creds.sessionToken, !serverURL.isEmpty else { return }
        isLoadingGroups = true
        defer { isLoadingGroups = false }
        do {
            let res = try await api.fetchGroups(baseURL: serverURL, token: token, filter: filter)
            applyGroupsResponse(res)
            if !filter.hasActiveFilters && filter.query.isEmpty {
                cache.saveGroups(res)
            }
            errorBanner = nil
        } catch {
            await handleAPIError(error)
        }
    }

    private func applyGroupsResponse(_ res: GroupsResponse) {
        allGroup = ConversationGroup.fromSummary(res.allGroup, items: itemsByGroup[ConversationGroup.allKey] ?? [])
        groups = res.groups.map { summary in
            ConversationGroup.fromSummary(summary, items: itemsByGroup[summary.key] ?? [])
        }
    }

    public func items(forGroup key: String) -> [VaultItem] {
        itemsByGroup[key] ?? []
    }

    public func group(forKey key: String) -> ConversationGroup {
        let cachedItems = itemsByGroup[key] ?? []
        if key == ConversationGroup.allKey {
            return ConversationGroup(
                key: allGroup.key,
                name: allGroup.name,
                items: cachedItems,
                totalCount: max(allGroup.totalCount, cachedItems.count),
                unreadCount: allGroup.unreadCount,
                highCount: allGroup.highCount,
                processingCount: allGroup.processingCount,
                latestTime: allGroup.latestTime,
                preview: allGroup.preview,
                isAllGroup: true
            )
        }
        if let g = groups.first(where: { $0.key == key }) {
            return ConversationGroup(
                key: g.key,
                name: g.name,
                items: cachedItems,
                totalCount: max(g.totalCount, cachedItems.count),
                unreadCount: g.unreadCount,
                highCount: g.highCount,
                processingCount: g.processingCount,
                latestTime: g.latestTime,
                preview: g.preview,
                isAllGroup: false
            )
        }
        return ConversationGroup(
            key: key,
            name: key,
            items: cachedItems,
            totalCount: cachedItems.count,
            unreadCount: cachedItems.filter { !$0.isRead }.count,
            latestTime: cachedItems.first?.createdAt ?? "",
            preview: cachedItems.first?.title ?? "",
            isAllGroup: false
        )
    }

    public func loadGroupItems(_ groupKey: String, reset: Bool = true) async {
        guard let token = creds.sessionToken, !serverURL.isEmpty else { return }
        if reset && (itemsByGroup[groupKey]?.isEmpty ?? true) {
            let cached = cache.loadItems(forGroup: groupKey)
            if !cached.isEmpty {
                itemsByGroup[groupKey] = cached
            }
        }
        let current = reset ? [] : (itemsByGroup[groupKey] ?? [])
        let offset = current.count
        loadingGroupKeys.insert(groupKey)
        defer { loadingGroupKeys.remove(groupKey) }
        do {
            let res = try await api.fetchItems(
                baseURL: serverURL,
                token: token,
                filter: filter,
                groupKey: groupKey,
                limit: 50,
                offset: offset
            )
            if reset {
                itemsByGroup[groupKey] = res.items
                if !filter.hasActiveFilters && filter.query.isEmpty {
                    cache.saveItems(res.items, forGroup: groupKey)
                }
            } else {
                let existingIDs = Set(current.map(\.id))
                let appended = res.items.filter { !existingIDs.contains($0.id) }
                itemsByGroup[groupKey] = current + appended
            }
            hasMoreByGroup[groupKey] = res.hasMore
            errorBanner = nil
        } catch {
            await handleAPIError(error)
        }
    }

    public func loadActionHub() async {
        guard let token = creds.sessionToken, !serverURL.isEmpty else { return }
        async let todosTask = api.fetchTodos(baseURL: serverURL, token: token, includeCompleted: true)
        async let codesTask = api.fetchCodesAndSchedules(baseURL: serverURL, token: token)
        if let t = try? await todosTask {
            todos = t.todos
            cache.saveTodos(t.todos)
        }
        if let cs = try? await codesTask {
            pickupCodes = cs.pickupCodes
            orderCodes = cs.orderCodes
            codes = cs.codes
            decisions = cs.decisions
            schedules = cs.schedules
            cache.saveCodesAndSchedules(cs)
        }
        updateWidgetSnapshot()
    }

    public func setItemsHandledState(ids: [String], isHandled: Bool) async {
        guard !ids.isEmpty, let token = creds.sessionToken else { return }
        do {
            try await api.markItemsHandled(baseURL: serverURL, token: token, itemIDs: ids, isHandled: isHandled)
            await loadActionHub()
            for key in itemsByGroup.keys {
                if var list = itemsByGroup[key] {
                    for idx in list.indices where ids.contains(list[idx].id) {
                        list[idx].isHandled = isHandled
                    }
                    itemsByGroup[key] = list
                }
            }
        } catch {
            await handleAPIError(error)
        }
    }

    private func updateWidgetSnapshot() {
        let openTodos = todos.filter { !$0.completed }
        let activePickups = pickupCodes.filter { !$0.isHandled }
        let pendingDecisionTitle = decisions.first(where: { !$0.isHandled })?.title
        let snapshot = WidgetSnapshot(
            updatedAt: Date(),
            unreadCount: unreadBadgeCount,
            pendingTodoCount: pendingTodoBadgeCount,
            topTodos: Array(openTodos.prefix(4)),
            topCodes: Array(activePickups.prefix(4)),
            latestHighTitle: pendingDecisionTitle ?? groups.first(where: { $0.highCount > 0 })?.preview
        )
        cache.saveWidgetSnapshot(snapshot)
    }

    // MARK: - Smart Non-disruptive Polling

    public func startPolling() {
        guard pollTask == nil else { return }
        pollTask = Task { [weak self] in
            while !Task.isCancelled {
                // Poll faster (4s) while items are actively processing in background LLM queue
                let interval = (self?.stats?.processingCount ?? 0) > 0 ? 4 : 15
                try? await Task.sleep(for: .seconds(interval))
                if Task.isCancelled { break }
                await self?.silentPollOnce()
            }
        }
    }

    public func stopPolling() {
        pollTask?.cancel()
        pollTask = nil
    }

    private func silentPollOnce() async {
        guard isAuthenticated, !isLocked, let token = creds.sessionToken, !serverURL.isEmpty else { return }
        guard let st = try? await api.fetchStats(baseURL: serverURL, token: token) else { return }
        let prevProcessing = stats?.processingCount ?? 0
        let sig = st.signature
        stats = st
        cache.saveStats(st)
        if sig != lastStatsSignature {
            lastStatsSignature = sig
            // Refresh groups & action hub smoothly; flag open detail screens without force-scrolling
            await loadGroups()
            await loadActionHub()
            if prevProcessing > 0 && st.processingCount < prevProcessing {
                // Background extraction completed: refresh currently loaded groups in place
                for key in itemsByGroup.keys {
                    await loadGroupItems(key, reset: true)
                }
            } else {
                hasNewServerUpdates = true
            }
        }
    }

    // MARK: - Item Mutations (Read, Edit, Toggle Action, Retry, Delete, Image)

    public func setItemsReadState(ids: [String], isRead: Bool) async {
        guard !ids.isEmpty, let token = creds.sessionToken else { return }
        let idSet = Set(ids)
        for key in itemsByGroup.keys {
            if var list = itemsByGroup[key] {
                for idx in list.indices where idSet.contains(list[idx].id) {
                    list[idx].isRead = isRead
                }
                itemsByGroup[key] = list
            }
        }
        do {
            _ = try await api.markItemsRead(baseURL: serverURL, token: token, itemIDs: ids, isRead: isRead)
            await loadStats()
            await loadGroups()
            updateWidgetSnapshot()
        } catch {
            await handleAPIError(error)
        }
    }

    public func markGroupRead(_ groupKey: String) async {
        guard let token = creds.sessionToken else { return }
        if var list = itemsByGroup[groupKey] {
            for idx in list.indices { list[idx].isRead = true }
            itemsByGroup[groupKey] = list
        }
        do {
            if groupKey == ConversationGroup.allKey {
                _ = try await api.markItemsRead(baseURL: serverURL, token: token, all: true, isRead: true)
            } else {
                _ = try await api.markItemsRead(baseURL: serverURL, token: token, groupKey: groupKey, isRead: true)
            }
            await loadStats()
            await loadGroups()
            updateWidgetSnapshot()
        } catch {
            await handleAPIError(error)
        }
    }

    public func markAllRead() async {
        await markGroupRead(ConversationGroup.allKey)
    }

    public func updateItem(id: String, payload: UpdateItemPayload) async throws -> VaultItem {
        let token = try requireToken()
        let updated = try await api.updateItem(baseURL: serverURL, token: token, id: id, payload: payload)
        replaceItemInMemory(updated)
        await loadStats()
        await loadGroups()
        await loadActionHub()
        return updated
    }

    public func toggleAction(itemID: String, actionText: String) async {
        guard let token = creds.sessionToken else { return }
        // Optimistic toggle in Action Hub
        for idx in todos.indices where todos[idx].itemID == itemID && todos[idx].action == actionText {
            todos[idx].completed.toggle()
        }
        do {
            let updated = try await api.updateItem(
                baseURL: serverURL,
                token: token,
                id: itemID,
                payload: UpdateItemPayload(toggleAction: actionText)
            )
            replaceItemInMemory(updated)
            await loadStats()
            await loadActionHub()
        } catch {
            await handleAPIError(error)
            await loadActionHub()
        }
    }

    public func retryItem(id: String, groupKey: String) async {
        guard let token = creds.sessionToken else { return }
        do {
            try await api.retryItem(baseURL: serverURL, token: token, id: id)
            await loadStats()
            await loadGroupItems(groupKey, reset: true)
        } catch {
            await handleAPIError(error)
        }
    }

    public func deleteItem(id: String) async {
        guard let token = creds.sessionToken else { return }
        for key in itemsByGroup.keys {
            itemsByGroup[key]?.removeAll { $0.id == id }
        }
        todos.removeAll { $0.itemID == id }
        codes.removeAll { $0.itemID == id }
        schedules.removeAll { $0.itemID == id }
        do {
            try await api.deleteItem(baseURL: serverURL, token: token, id: id)
            await loadStats()
            await loadGroups()
            updateWidgetSnapshot()
        } catch {
            await handleAPIError(error)
        }
    }

    public func loadImageData(forItemID itemID: String) async -> Data? {
        if let cached = imageCache[itemID] { return cached }
        guard let token = creds.sessionToken, !serverURL.isEmpty else { return nil }
        if let data = try? await api.fetchItemImage(baseURL: serverURL, token: token, itemID: itemID) {
            imageCache[itemID] = data
            return data
        }
        return nil
    }

    private func replaceItemInMemory(_ updated: VaultItem) {
        for key in itemsByGroup.keys {
            if var list = itemsByGroup[key], let idx = list.firstIndex(where: { $0.id == updated.id }) {
                list[idx] = updated
                itemsByGroup[key] = list
            }
        }
    }

    // MARK: - Persistent SSE Streaming AI Chat

    public func messages(forGroup key: String) -> [ChatMessage] {
        dialogByGroup[key] ?? []
    }

    public func loadChatHistory(forGroup key: String) async {
        guard let token = creds.sessionToken, !serverURL.isEmpty else { return }
        if let msgs = try? await api.fetchChatHistory(baseURL: serverURL, token: token, groupKey: key) {
            dialogByGroup[key] = msgs
        }
    }

    public func clearDialog(forGroup key: String) async {
        dialogByGroup[key] = []
        guard let token = creds.sessionToken, !serverURL.isEmpty else { return }
        try? await api.clearChatHistory(baseURL: serverURL, token: token, groupKey: key)
    }

    public func sendChat(groupKey: String, message: String) async {
        let trimmed = message.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !sendingChatGroups.contains(groupKey) else { return }
        guard let token = creds.sessionToken else { return }

        let targetGroup = group(forKey: groupKey)
        let existingHistory = dialogByGroup[groupKey] ?? []

        let userMsg = ChatMessage(role: .user, content: trimmed)
        let assistantID = UUID().uuidString
        let pendingMsg = ChatMessage(id: assistantID, role: .assistant, content: "", isPending: true)
        dialogByGroup[groupKey, default: []].append(contentsOf: [userMsg, pendingMsg])
        sendingChatGroups.insert(groupKey)
        defer { sendingChatGroups.remove(groupKey) }

        let groupTitle = targetGroup.isAllGroup ? "全部汇总（AI 信息管家）" : targetGroup.name
        let stream = api.streamChat(
            baseURL: serverURL,
            token: token,
            message: trimmed,
            groupKey: groupKey,
            groupName: groupTitle,
            itemIDs: targetGroup.items.map(\.id),
            filter: filter,
            history: existingHistory
        )

        var accumulated = ""
        do {
            for try await event in stream {
                switch event {
                case .meta:
                    break
                case .delta(let chunk):
                    accumulated += chunk
                    updateAssistantMessage(groupKey: groupKey, id: assistantID, content: accumulated, isPending: false)
                case .done(let reply, _):
                    let final = reply.isEmpty ? accumulated : reply
                    updateAssistantMessage(groupKey: groupKey, id: assistantID, content: final, isPending: false)
                case .error(let errMsg):
                    updateAssistantMessage(groupKey: groupKey, id: assistantID, content: "请求失败：\(errMsg)", isPending: false)
                }
            }
            if accumulated.isEmpty, let msg = dialogByGroup[groupKey]?.first(where: { $0.id == assistantID }), msg.isPending {
                updateAssistantMessage(groupKey: groupKey, id: assistantID, content: "（未收到回复，请重试）", isPending: false)
            }
        } catch {
            await handleAPIError(error)
            let fallback = accumulated.isEmpty ? "请求失败：\(errDescription(error))" : accumulated
            updateAssistantMessage(groupKey: groupKey, id: assistantID, content: fallback, isPending: false)
        }
    }

    private func updateAssistantMessage(groupKey: String, id: String, content: String, isPending: Bool) {
        guard var list = dialogByGroup[groupKey], let idx = list.firstIndex(where: { $0.id == id }) else { return }
        list[idx].content = content
        list[idx].isPending = isPending
        dialogByGroup[groupKey] = list
    }

    // MARK: - Digest

    public func loadDigest() async {
        guard let token = creds.sessionToken, !serverURL.isEmpty else { return }
        isLoadingDigest = true
        defer { isLoadingDigest = false }
        let day = VaultDateFormat.dayString(from: digestDate)
        do {
            digestMarkdown = try await api.fetchDigest(baseURL: serverURL, token: token, date: day)
        } catch {
            await handleAPIError(error)
            digestMarkdown = "加载失败：\(errDescription(error))"
        }
    }

    // MARK: - Async Ingest, Test Ingest & Offline Queue

    public func submitIngest(
        source: String,
        appName: String,
        sender: String,
        content: String,
        imageData: Data?
    ) async throws -> IngestResponse {
        let token = try requireToken()
        do {
            let res = try await api.ingest(
                baseURL: serverURL,
                token: token,
                source: source,
                appName: appName,
                sender: sender,
                content: content,
                imageData: imageData,
                asyncMode: true
            )
            await refreshAll()
            return res
        } catch let err as VaultAPIError where !err.isUnauthorized {
            // Queue locally so user's note/screenshot is never lost offline
            let queued = PendingIngestPayload(
                source: source,
                appName: appName,
                sender: sender,
                content: content,
                imageData: imageData
            )
            cache.enqueuePending(queued)
            pendingQueueCount = cache.loadPendingQueue().count
            throw VaultAPIError.networkError("当前网络不可用，已保存到本地离线队列，恢复连接后会自动上传。")
        }
    }

    public func sendTestIngest() async throws -> IngestResponse {
        let token = try requireToken()
        let res = try await api.sendTestIngest(baseURL: serverURL, token: token)
        await refreshAll()
        return res
    }

    public func flushPendingIngests() async {
        let queue = cache.loadPendingQueue()
        pendingQueueCount = queue.count
        guard !queue.isEmpty, !serverURL.isEmpty else { return }
        let token = creds.sessionToken ?? creds.vaultToken
        guard let token, !token.isEmpty else { return }

        var uploadedAny = false
        for entry in queue {
            do {
                _ = try await api.ingest(
                    baseURL: serverURL,
                    token: token,
                    source: entry.source,
                    appName: entry.appName,
                    sender: entry.sender,
                    content: entry.content,
                    imageData: entry.decodedImageData,
                    asyncMode: true
                )
                cache.removePending(id: entry.id)
                uploadedAny = true
            } catch {
                break
            }
        }
        pendingQueueCount = cache.loadPendingQueue().count
        if uploadedAny {
            await refreshAll()
        }
    }

    // MARK: - Helpers

    private func requireToken() throws -> String {
        guard let token = creds.sessionToken, !token.isEmpty else {
            throw VaultAPIError.unauthorized("请先登录")
        }
        return token
    }

    private func handleAPIError(_ error: Error) async {
        if let apiErr = error as? VaultAPIError, apiErr.isUnauthorized {
            if creds.rememberPassword,
               !creds.username.isEmpty,
               let savedPass = creds.password,
               !savedPass.isEmpty,
               await performSilentLogin(url: serverURL, user: creds.username, pass: savedPass) {
                return
            }
            creds.sessionToken = nil
            isAuthenticated = false
            stopPolling()
        } else {
            errorBanner = errDescription(error)
        }
    }

    private func errDescription(_ error: Error) -> String {
        (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
    }
}
