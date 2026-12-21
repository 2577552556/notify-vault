import Foundation

public enum VaultAPIError: LocalizedError, Sendable {
    case invalidServerURL
    case unauthorized(String)
    case httpError(Int, String)
    case decodingError(String)
    case networkError(String)

    public var errorDescription: String? {
        switch self {
        case .invalidServerURL:
            return "服务器地址无效，请检查格式（如 https://vault.example.com 或 http://192.168.1.10:8000）"
        case .unauthorized(let msg):
            return msg.isEmpty ? "登录已过期，请重新登录" : msg
        case .httpError(_, let msg):
            return msg
        case .decodingError(let msg):
            return "数据解析失败：\(msg)"
        case .networkError(let msg):
            return "网络连接失败：\(msg)"
        }
    }

    public var isUnauthorized: Bool {
        if case .unauthorized = self { return true }
        return false
    }
}

public final class VaultAPIClient: @unchecked Sendable {
    private let session: URLSession
    private let decoder: JSONDecoder

    public init() {
        let config = URLSessionConfiguration.default
        config.timeoutIntervalForRequest = 30
        config.timeoutIntervalForResource = 120
        config.httpShouldSetCookies = false
        config.httpCookieAcceptPolicy = .never
        self.session = URLSession(configuration: config)
        self.decoder = JSONDecoder()
    }

    private func buildURL(baseURL: String, path: String, queryItems: [URLQueryItem] = []) throws -> URL {
        let normalized = VaultCredentialsStore.normalizeServerURL(baseURL)
        guard !normalized.isEmpty, var components = URLComponents(string: normalized + path) else {
            throw VaultAPIError.invalidServerURL
        }
        if !queryItems.isEmpty {
            components.queryItems = queryItems
        }
        guard let url = components.url else {
            throw VaultAPIError.invalidServerURL
        }
        return url
    }

    private func perform(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await session.data(for: request)
        } catch {
            throw VaultAPIError.networkError(error.localizedDescription)
        }

        guard let http = response as? HTTPURLResponse else {
            throw VaultAPIError.networkError("无效的服务器响应")
        }

        if http.statusCode == 401 {
            let detail = (try? decoder.decode(APIErrorPayload.self, from: data).detail) ?? "请先登录"
            throw VaultAPIError.unauthorized(detail)
        }

        guard (200..<300).contains(http.statusCode) else {
            let detail = (try? decoder.decode(APIErrorPayload.self, from: data).detail)
                ?? String(data: data, encoding: .utf8)
                ?? "HTTP \(http.statusCode)"
            throw VaultAPIError.httpError(http.statusCode, detail)
        }

        return (data, http)
    }

    private func decode<T: Decodable>(_ type: T.Type, from data: Data) throws -> T {
        do {
            return try decoder.decode(type, from: data)
        } catch {
            throw VaultAPIError.decodingError(error.localizedDescription)
        }
    }

    private func authorizedRequest(
        url: URL,
        method: String = "GET",
        token: String?,
        contentType: String? = nil,
        timeout: TimeInterval = 30
    ) -> URLRequest {
        var req = URLRequest(url: url, timeoutInterval: timeout)
        req.httpMethod = method
        if let token, !token.isEmpty {
            req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        }
        if let contentType {
            req.setValue(contentType, forHTTPHeaderField: "Content-Type")
        }
        return req
    }

    private func filterQueryItems(_ filter: VaultFilter) -> [URLQueryItem] {
        var query: [URLQueryItem] = []
        if !filter.query.isEmpty { query.append(URLQueryItem(name: "q", value: filter.query)) }
        if !filter.category.isEmpty { query.append(URLQueryItem(name: "category", value: filter.category)) }
        if !filter.source.isEmpty { query.append(URLQueryItem(name: "source", value: filter.source)) }
        if !filter.importance.isEmpty { query.append(URLQueryItem(name: "importance", value: filter.importance)) }
        if !filter.dateFrom.isEmpty { query.append(URLQueryItem(name: "date_from", value: filter.dateFrom)) }
        if !filter.dateTo.isEmpty { query.append(URLQueryItem(name: "date_to", value: filter.dateTo)) }
        if filter.readStatus != .all { query.append(URLQueryItem(name: "read_status", value: filter.readStatus.rawValue)) }
        if !filter.status.isEmpty { query.append(URLQueryItem(name: "status", value: filter.status)) }
        if filter.hasTodos { query.append(URLQueryItem(name: "has_todos", value: "true")) }
        if filter.includeNoise { query.append(URLQueryItem(name: "include_noise", value: "true")) }
        return query
    }

    // MARK: - Health & Auth

    public func checkHealth(baseURL: String) async throws -> HealthResponse {
        let url = try buildURL(baseURL: baseURL, path: "/health")
        let req = URLRequest(url: url, timeoutInterval: 10)
        let (data, _) = try await perform(req)
        return try decode(HealthResponse.self, from: data)
    }

    public func login(baseURL: String, username: String, password: String) async throws -> LoginResponse {
        let url = try buildURL(baseURL: baseURL, path: "/api/auth/login")
        var req = authorizedRequest(url: url, method: "POST", token: nil, contentType: "application/json")
        req.httpBody = try JSONSerialization.data(withJSONObject: [
            "username": username,
            "password": password,
        ])
        let (data, _) = try await perform(req)
        return try decode(LoginResponse.self, from: data)
    }

    public func checkAuth(baseURL: String, token: String) async throws -> AuthCheckResponse {
        let url = try buildURL(baseURL: baseURL, path: "/api/auth/check")
        let req = authorizedRequest(url: url, token: token)
        let (data, _) = try await perform(req)
        return try decode(AuthCheckResponse.self, from: data)
    }

    public func logout(baseURL: String, token: String?) async {
        guard let url = try? buildURL(baseURL: baseURL, path: "/api/auth/logout") else { return }
        let req = authorizedRequest(url: url, method: "POST", token: token)
        _ = try? await session.data(for: req)
    }

    public func changePassword(
        baseURL: String,
        token: String,
        currentPassword: String,
        newPassword: String
    ) async throws -> ChangePasswordResponse {
        let url = try buildURL(baseURL: baseURL, path: "/api/auth/change-password")
        var req = authorizedRequest(url: url, method: "POST", token: token, contentType: "application/json")
        req.httpBody = try JSONSerialization.data(withJSONObject: [
            "current_password": currentPassword,
            "new_password": newPassword,
        ])
        let (data, _) = try await perform(req)
        return try decode(ChangePasswordResponse.self, from: data)
    }

    // MARK: - Groups, Items, Stats, Action Hub

    public func fetchStats(baseURL: String, token: String) async throws -> VaultStats {
        let url = try buildURL(baseURL: baseURL, path: "/api/stats")
        let req = authorizedRequest(url: url, token: token)
        let (data, _) = try await perform(req)
        return try decode(VaultStats.self, from: data)
    }

    public func fetchGroups(
        baseURL: String,
        token: String,
        filter: VaultFilter
    ) async throws -> GroupsResponse {
        let query = filterQueryItems(filter)
        let url = try buildURL(baseURL: baseURL, path: "/api/groups", queryItems: query)
        let req = authorizedRequest(url: url, token: token)
        let (data, _) = try await perform(req)
        return try decode(GroupsResponse.self, from: data)
    }

    public func fetchItems(
        baseURL: String,
        token: String,
        filter: VaultFilter,
        groupKey: String = "",
        limit: Int = 60,
        offset: Int = 0
    ) async throws -> ItemsResponse {
        var query = filterQueryItems(filter)
        query.append(URLQueryItem(name: "limit", value: String(limit)))
        query.append(URLQueryItem(name: "offset", value: String(offset)))
        if !groupKey.isEmpty && groupKey != ConversationGroup.allKey {
            query.append(URLQueryItem(name: "group_key", value: groupKey))
        }
        let url = try buildURL(baseURL: baseURL, path: "/api/items", queryItems: query)
        let req = authorizedRequest(url: url, token: token)
        let (data, _) = try await perform(req)
        return try decode(ItemsResponse.self, from: data)
    }

    public func fetchTodos(baseURL: String, token: String, includeCompleted: Bool = true) async throws -> TodosResponse {
        let query = [URLQueryItem(name: "include_completed", value: includeCompleted ? "true" : "false")]
        let url = try buildURL(baseURL: baseURL, path: "/api/todos", queryItems: query)
        let req = authorizedRequest(url: url, token: token)
        let (data, _) = try await perform(req)
        return try decode(TodosResponse.self, from: data)
    }

    public func fetchCodesAndSchedules(baseURL: String, token: String) async throws -> CodesAndSchedulesResponse {
        let url = try buildURL(baseURL: baseURL, path: "/api/codes")
        let req = authorizedRequest(url: url, token: token)
        let (data, _) = try await perform(req)
        return try decode(CodesAndSchedulesResponse.self, from: data)
    }

    public func fetchItemImage(baseURL: String, token: String, itemID: String) async throws -> Data {
        let encoded = itemID.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? itemID
        let url = try buildURL(baseURL: baseURL, path: "/api/items/\(encoded)/image")
        let req = authorizedRequest(url: url, token: token, timeout: 30)
        let (data, _) = try await perform(req)
        return data
    }

    public func updateItem(
        baseURL: String,
        token: String,
        id: String,
        payload: UpdateItemPayload
    ) async throws -> VaultItem {
        let encoded = id.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? id
        let url = try buildURL(baseURL: baseURL, path: "/api/items/\(encoded)")
        var req = authorizedRequest(url: url, method: "PATCH", token: token, contentType: "application/json")
        req.httpBody = try JSONSerialization.data(withJSONObject: payload.toDictionary())
        let (data, _) = try await perform(req)
        return try decode(UpdateItemResponse.self, from: data).item
    }

    public func markItemsHandled(
        baseURL: String,
        token: String,
        itemIDs: [String],
        isHandled: Bool = true
    ) async throws {
        let url = try buildURL(baseURL: baseURL, path: "/api/items/mark-handled")
        var req = authorizedRequest(url: url, method: "POST", token: token, contentType: "application/json")
        req.httpBody = try JSONSerialization.data(withJSONObject: [
            "item_ids": itemIDs,
            "is_handled": isHandled,
        ])
        _ = try await perform(req)
    }

    public func retryItem(baseURL: String, token: String, id: String) async throws {
        let encoded = id.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? id
        let url = try buildURL(baseURL: baseURL, path: "/api/items/\(encoded)/retry")
        let req = authorizedRequest(url: url, method: "POST", token: token)
        _ = try await perform(req)
    }

    public func markItemsRead(
        baseURL: String,
        token: String,
        itemIDs: [String]? = nil,
        groupKey: String? = nil,
        all: Bool = false,
        isRead: Bool = true
    ) async throws -> MarkReadResponse {
        let url = try buildURL(baseURL: baseURL, path: "/api/items/mark-read")
        var req = authorizedRequest(url: url, method: "POST", token: token, contentType: "application/json")
        var body: [String: Any] = ["is_read": isRead]
        if all {
            body["all"] = true
        } else if let groupKey, !groupKey.isEmpty {
            body["group_key"] = groupKey
        } else if let itemIDs {
            body["item_ids"] = itemIDs
        }
        req.httpBody = try JSONSerialization.data(withJSONObject: body)
        let (data, _) = try await perform(req)
        return try decode(MarkReadResponse.self, from: data)
    }

    public func deleteItem(baseURL: String, token: String, id: String) async throws {
        let encoded = id.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? id
        let url = try buildURL(baseURL: baseURL, path: "/api/items/\(encoded)")
        let req = authorizedRequest(url: url, method: "DELETE", token: token)
        _ = try await perform(req)
    }

    // MARK: - AI Chat (Persistent History + SSE Streaming)

    public func fetchChatHistory(baseURL: String, token: String, groupKey: String) async throws -> [ChatMessage] {
        let url = try buildURL(
            baseURL: baseURL,
            path: "/api/chat/history",
            queryItems: [URLQueryItem(name: "group_key", value: groupKey)]
        )
        let req = authorizedRequest(url: url, token: token)
        let (data, _) = try await perform(req)
        let res = try decode(ChatHistoryResponse.self, from: data)
        return res.messages.map { $0.toChatMessage() }
    }

    public func clearChatHistory(baseURL: String, token: String, groupKey: String) async throws {
        let url = try buildURL(
            baseURL: baseURL,
            path: "/api/chat/history",
            queryItems: [URLQueryItem(name: "group_key", value: groupKey)]
        )
        let req = authorizedRequest(url: url, method: "DELETE", token: token)
        _ = try await perform(req)
    }

    public func streamChat(
        baseURL: String,
        token: String,
        message: String,
        groupKey: String,
        groupName: String,
        itemIDs: [String],
        filter: VaultFilter,
        history: [ChatMessage]
    ) -> AsyncThrowingStream<ChatStreamEvent, Error> {
        AsyncThrowingStream { continuation in
            let task = Task {
                do {
                    let url = try buildURL(baseURL: baseURL, path: "/api/chat/stream")
                    var req = authorizedRequest(
                        url: url,
                        method: "POST",
                        token: token,
                        contentType: "application/json",
                        timeout: 120
                    )
                    req.setValue("text/event-stream", forHTTPHeaderField: "Accept")
                    let historyPayload: [[String: String]] = history
                        .filter { !$0.isPending }
                        .suffix(12)
                        .map { ["role": $0.role.rawValue, "content": $0.content] }

                    var body: [String: Any] = [
                        "message": message,
                        "group_key": groupKey,
                        "group_name": groupName,
                        "filters": filter.toDictionary(),
                        "history": historyPayload,
                    ]
                    if !itemIDs.isEmpty {
                        body["item_ids"] = Array(itemIDs.prefix(60))
                    }
                    req.httpBody = try JSONSerialization.data(withJSONObject: body)

                    let (bytes, response) = try await session.bytes(for: req)
                    guard let http = response as? HTTPURLResponse else {
                        throw VaultAPIError.networkError("无效的流式响应")
                    }
                    if http.statusCode == 401 {
                        throw VaultAPIError.unauthorized("登录已过期，请重新登录")
                    }
                    guard (200..<300).contains(http.statusCode) else {
                        throw VaultAPIError.httpError(http.statusCode, "流式请求失败 (HTTP \(http.statusCode))")
                    }

                    for try await rawLine in bytes.lines {
                        let line = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
                        guard line.hasPrefix("data:") else { continue }
                        let payloadStr = String(line.dropFirst(5)).trimmingCharacters(in: .whitespaces)
                        guard !payloadStr.isEmpty,
                              let jsonData = payloadStr.data(using: .utf8),
                              let obj = try? JSONSerialization.jsonObject(with: jsonData) as? [String: Any],
                              let type = obj["type"] as? String else {
                            continue
                        }
                        switch type {
                        case "meta":
                            let matched = obj["matched_count"] as? Int ?? 0
                            let used = obj["used_count"] as? Int ?? 0
                            continuation.yield(.meta(matchedCount: matched, usedCount: used))
                        case "delta":
                            if let piece = obj["content"] as? String, !piece.isEmpty {
                                continuation.yield(.delta(piece))
                            }
                        case "done":
                            let reply = obj["reply"] as? String ?? ""
                            let tokens = obj["tokens_used"] as? Int ?? 0
                            continuation.yield(.done(reply: reply, tokensUsed: tokens))
                        case "error":
                            let err = obj["error"] as? String ?? "未知错误"
                            continuation.yield(.error(err))
                        default:
                            break
                        }
                    }
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in
                task.cancel()
            }
        }
    }

    // MARK: - Daily Digest

    public func fetchDigest(baseURL: String, token: String, date: String) async throws -> String {
        var query: [URLQueryItem] = []
        if !date.isEmpty {
            query.append(URLQueryItem(name: "date", value: date))
        }
        let url = try buildURL(baseURL: baseURL, path: "/api/digest", queryItems: query)
        let req = authorizedRequest(url: url, token: token)
        let (data, _) = try await perform(req)
        return String(data: data, encoding: .utf8) ?? ""
    }

    // MARK: - Ingest (Instant Async by Default)

    public func sendTestIngest(baseURL: String, token: String) async throws -> IngestResponse {
        let url = try buildURL(baseURL: baseURL, path: "/api/ingest/test")
        let req = authorizedRequest(url: url, method: "POST", token: token)
        let (data, _) = try await perform(req)
        return try decode(IngestResponse.self, from: data)
    }

    public func ingest(
        baseURL: String,
        token: String,
        source: String,
        appName: String = "",
        sender: String = "",
        title: String = "",
        content: String = "",
        imageData: Data? = nil,
        imageFilename: String = "screenshot.jpg",
        imageMimeType: String = "image/jpeg",
        asyncMode: Bool = true
    ) async throws -> IngestResponse {
        let query = [URLQueryItem(name: "async", value: asyncMode ? "1" : "0")]
        let url = try buildURL(baseURL: baseURL, path: "/api/ingest", queryItems: query)
        let timeout: TimeInterval = asyncMode ? 20 : 95

        if let imageData, !imageData.isEmpty {
            let boundary = "Boundary-\(UUID().uuidString)"
            var req = authorizedRequest(
                url: url,
                method: "POST",
                token: token,
                contentType: "multipart/form-data; boundary=\(boundary)",
                timeout: timeout
            )
            var body = Data()

            func appendField(_ name: String, _ value: String) {
                guard !value.isEmpty else { return }
                body.append("--\(boundary)\r\n".data(using: .utf8)!)
                body.append("Content-Disposition: form-data; name=\"\(name)\"\r\n\r\n".data(using: .utf8)!)
                body.append("\(value)\r\n".data(using: .utf8)!)
            }

            appendField("source", source)
            appendField("app", appName)
            appendField("sender", sender)
            appendField("title", title)
            appendField("content", content)
            appendField("async", asyncMode ? "1" : "0")

            body.append("--\(boundary)\r\n".data(using: .utf8)!)
            body.append(
                "Content-Disposition: form-data; name=\"image\"; filename=\"\(imageFilename)\"\r\n"
                    .data(using: .utf8)!
            )
            body.append("Content-Type: \(imageMimeType)\r\n\r\n".data(using: .utf8)!)
            body.append(imageData)
            body.append("\r\n--\(boundary)--\r\n".data(using: .utf8)!)

            req.httpBody = body
            let (data, _) = try await perform(req)
            return try decode(IngestResponse.self, from: data)
        } else {
            var req = authorizedRequest(
                url: url,
                method: "POST",
                token: token,
                contentType: "application/json",
                timeout: timeout
            )
            let payload: [String: Any] = [
                "source": source,
                "app": appName,
                "sender": sender,
                "title": title,
                "content": content,
                "async": asyncMode,
            ]
            req.httpBody = try JSONSerialization.data(withJSONObject: payload)
            let (data, _) = try await perform(req)
            return try decode(IngestResponse.self, from: data)
        }
    }
}
