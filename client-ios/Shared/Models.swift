import Foundation

// MARK: - Domain Models

public struct VaultEntities: Codable, Hashable, Sendable {
    public var dates: [String]
    public var amounts: [String]
    public var people: [String]
    public var locations: [String]
    public var codes: [String]
    public var links: [String]

    public init(
        dates: [String] = [],
        amounts: [String] = [],
        people: [String] = [],
        locations: [String] = [],
        codes: [String] = [],
        links: [String] = []
    ) {
        self.dates = dates
        self.amounts = amounts
        self.people = people
        self.locations = locations
        self.codes = codes
        self.links = links
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        dates = (try? c.decode([String].self, forKey: .dates)) ?? []
        amounts = (try? c.decode([String].self, forKey: .amounts)) ?? []
        people = (try? c.decode([String].self, forKey: .people)) ?? []
        locations = (try? c.decode([String].self, forKey: .locations)) ?? []
        codes = (try? c.decode([String].self, forKey: .codes)) ?? []
        links = (try? c.decode([String].self, forKey: .links)) ?? []
    }

    public var isEmpty: Bool {
        dates.isEmpty && amounts.isEmpty && people.isEmpty
            && locations.isEmpty && codes.isEmpty && links.isEmpty
    }
}

public struct VaultItem: Codable, Identifiable, Hashable, Sendable {
    public let id: String
    public let source: String
    public let sourceLabel: String
    public var appName: String
    public var projectName: String
    public var serverGroupKey: String
    public var sender: String
    public let inputTitle: String
    public let rawContent: String
    public let receivedAt: String
    public let createdAt: String
    public let dayKey: String
    public var title: String
    public var summary: String
    public var domain: String
    public var domainLabel: String
    public var category: String
    public var categoryLabel: String
    public var intent: String
    public var intentLabel: String
    public var importance: String
    public var isNoise: Bool
    public var isRead: Bool
    public var isHandled: Bool
    public var status: String
    public var errorMessage: String
    public let keyPoints: [String]
    public var actionItems: [String]
    public var completedActions: [String]
    public let entities: VaultEntities
    public var tags: [String]
    public let hasImage: Bool
    public let imageURL: String
    public let model: String
    public let tokensUsed: Int

    enum CodingKeys: String, CodingKey {
        case id, source, sender, title, summary, domain, category, intent, importance, entities, tags, model, status
        case sourceLabel = "source_label"
        case appName = "app_name"
        case projectName = "project_name"
        case serverGroupKey = "group_key"
        case inputTitle = "input_title"
        case rawContent = "raw_content"
        case receivedAt = "received_at"
        case createdAt = "created_at"
        case dayKey = "day_key"
        case domainLabel = "domain_label"
        case categoryLabel = "category_label"
        case intentLabel = "intent_label"
        case isNoise = "is_noise"
        case isRead = "is_read"
        case isHandled = "is_handled"
        case errorMessage = "error_message"
        case keyPoints = "key_points"
        case actionItems = "action_items"
        case completedActions = "completed_actions"
        case hasImage = "has_image"
        case imageURL = "image_url"
        case tokensUsed = "tokens_used"
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        source = (try? c.decode(String.self, forKey: .source)) ?? "other"
        sourceLabel = (try? c.decode(String.self, forKey: .sourceLabel)) ?? source
        appName = (try? c.decode(String.self, forKey: .appName)) ?? ""
        projectName = (try? c.decode(String.self, forKey: .projectName)) ?? ""
        serverGroupKey = (try? c.decode(String.self, forKey: .serverGroupKey)) ?? ""
        sender = (try? c.decode(String.self, forKey: .sender)) ?? ""
        inputTitle = (try? c.decode(String.self, forKey: .inputTitle)) ?? ""
        rawContent = (try? c.decode(String.self, forKey: .rawContent)) ?? ""
        receivedAt = (try? c.decode(String.self, forKey: .receivedAt)) ?? ""
        createdAt = (try? c.decode(String.self, forKey: .createdAt)) ?? ""
        dayKey = (try? c.decode(String.self, forKey: .dayKey)) ?? ""
        title = (try? c.decode(String.self, forKey: .title)) ?? "未命名记录"
        summary = (try? c.decode(String.self, forKey: .summary)) ?? ""
        domain = (try? c.decode(String.self, forKey: .domain)) ?? "life"
        domainLabel = (try? c.decode(String.self, forKey: .domainLabel)) ?? domain
        category = (try? c.decode(String.self, forKey: .category)) ?? "memo"
        categoryLabel = (try? c.decode(String.self, forKey: .categoryLabel)) ?? category
        intent = (try? c.decode(String.self, forKey: .intent)) ?? "fyi"
        intentLabel = (try? c.decode(String.self, forKey: .intentLabel)) ?? intent
        importance = (try? c.decode(String.self, forKey: .importance)) ?? "medium"
        isNoise = (try? c.decode(Bool.self, forKey: .isNoise)) ?? false
        isRead = (try? c.decode(Bool.self, forKey: .isRead)) ?? false
        isHandled = (try? c.decode(Bool.self, forKey: .isHandled)) ?? false
        status = (try? c.decode(String.self, forKey: .status)) ?? "ready"
        errorMessage = (try? c.decode(String.self, forKey: .errorMessage)) ?? ""
        keyPoints = (try? c.decode([String].self, forKey: .keyPoints)) ?? []
        actionItems = (try? c.decode([String].self, forKey: .actionItems)) ?? []
        completedActions = (try? c.decode([String].self, forKey: .completedActions)) ?? []
        entities = (try? c.decode(VaultEntities.self, forKey: .entities)) ?? VaultEntities()
        tags = (try? c.decode([String].self, forKey: .tags)) ?? []
        hasImage = (try? c.decode(Bool.self, forKey: .hasImage)) ?? false
        imageURL = (try? c.decode(String.self, forKey: .imageURL)) ?? ""
        model = (try? c.decode(String.self, forKey: .model)) ?? ""
        tokensUsed = (try? c.decode(Int.self, forKey: .tokensUsed)) ?? 0
    }

    public init(
        id: String,
        source: String = "notification",
        sourceLabel: String = "iPhone 通知",
        appName: String = "",
        projectName: String = "",
        serverGroupKey: String = "",
        sender: String = "",
        inputTitle: String = "",
        rawContent: String = "",
        receivedAt: String = "",
        createdAt: String = "",
        dayKey: String = "",
        title: String,
        summary: String,
        domain: String = "life",
        domainLabel: String = "生活日常",
        category: String = "memo",
        categoryLabel: String = "个人备忘 / 资料",
        intent: String = "fyi",
        intentLabel: String = "知悉归档",
        importance: String = "medium",
        isNoise: Bool = false,
        isRead: Bool = false,
        isHandled: Bool = false,
        status: String = "ready",
        errorMessage: String = "",
        keyPoints: [String] = [],
        actionItems: [String] = [],
        completedActions: [String] = [],
        entities: VaultEntities = VaultEntities(),
        tags: [String] = [],
        hasImage: Bool = false,
        imageURL: String = "",
        model: String = "",
        tokensUsed: Int = 0
    ) {
        self.id = id
        self.source = source
        self.sourceLabel = sourceLabel
        self.appName = appName
        self.projectName = projectName
        self.serverGroupKey = serverGroupKey
        self.sender = sender
        self.inputTitle = inputTitle
        self.rawContent = rawContent
        self.receivedAt = receivedAt
        self.createdAt = createdAt
        self.dayKey = dayKey
        self.title = title
        self.summary = summary
        self.domain = domain
        self.domainLabel = domainLabel
        self.category = category
        self.categoryLabel = categoryLabel
        self.intent = intent
        self.intentLabel = intentLabel
        self.importance = importance
        self.isNoise = isNoise
        self.isRead = isRead
        self.isHandled = isHandled
        self.status = status
        self.errorMessage = errorMessage
        self.keyPoints = keyPoints
        self.actionItems = actionItems
        self.completedActions = completedActions
        self.entities = entities
        self.tags = tags
        self.hasImage = hasImage
        self.imageURL = imageURL
        self.model = model
        self.tokensUsed = tokensUsed
    }

    public var isProcessing: Bool { status == "processing" }
    public var isFailed: Bool { status == "failed" }

    public var groupName: String {
        if !serverGroupKey.isEmpty {
            return serverGroupKey
        }
        let app = appName.trimmingCharacters(in: .whitespacesAndNewlines)
        let proj = projectName.trimmingCharacters(in: .whitespacesAndNewlines)
        if !proj.isEmpty {
            return app.isEmpty ? proj : "\(app) · \(proj)"
        }
        if !app.isEmpty {
            return app
        }
        let snd = sender.trimmingCharacters(in: .whitespacesAndNewlines)
        if !snd.isEmpty {
            return snd
        }
        return sourceLabel.isEmpty ? "其他项目" : sourceLabel
    }
}

public struct ServerGroupSummary: Codable, Identifiable, Hashable, Sendable {
    public let key: String
    public let name: String
    public let count: Int
    public let unreadCount: Int
    public let highCount: Int
    public let processingCount: Int
    public let latestTime: String
    public let preview: String

    public var id: String { key }
    public var isAllGroup: Bool { key == ConversationGroup.allKey }

    public var avatarCharacter: String {
        if isAllGroup { return "全" }
        return name.first.map { String($0) } ?? "项"
    }

    enum CodingKeys: String, CodingKey {
        case key, name, count, preview
        case unreadCount = "unread_count"
        case highCount = "high_count"
        case processingCount = "processing_count"
        case latestTime = "latest_time"
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        key = try c.decode(String.self, forKey: .key)
        name = (try? c.decode(String.self, forKey: .name)) ?? key
        count = (try? c.decode(Int.self, forKey: .count)) ?? 0
        unreadCount = (try? c.decode(Int.self, forKey: .unreadCount)) ?? 0
        highCount = (try? c.decode(Int.self, forKey: .highCount)) ?? 0
        processingCount = (try? c.decode(Int.self, forKey: .processingCount)) ?? 0
        latestTime = (try? c.decode(String.self, forKey: .latestTime)) ?? ""
        preview = (try? c.decode(String.self, forKey: .preview)) ?? ""
    }

    public init(
        key: String,
        name: String,
        count: Int,
        unreadCount: Int,
        highCount: Int = 0,
        processingCount: Int = 0,
        latestTime: String,
        preview: String
    ) {
        self.key = key
        self.name = name
        self.count = count
        self.unreadCount = unreadCount
        self.highCount = highCount
        self.processingCount = processingCount
        self.latestTime = latestTime
        self.preview = preview
    }
}

public struct GroupsResponse: Codable, Sendable {
    public let totalItems: Int
    public let totalUnread: Int
    public let allGroup: ServerGroupSummary
    public let groups: [ServerGroupSummary]

    enum CodingKeys: String, CodingKey {
        case groups
        case totalItems = "total_items"
        case totalUnread = "total_unread"
        case allGroup = "all_group"
    }
}

public struct ConversationGroup: Identifiable, Hashable, Sendable {
    public static let allKey = "__ALL__"

    public let key: String
    public let name: String
    public let items: [VaultItem]
    public let totalCount: Int
    public let unreadCount: Int
    public let highCount: Int
    public let processingCount: Int
    public let latestTime: String
    public let preview: String
    public let isAllGroup: Bool

    public var id: String { key }

    public var avatarCharacter: String {
        if isAllGroup { return "全" }
        return name.first.map { String($0) } ?? "项"
    }

    public init(
        key: String,
        name: String,
        items: [VaultItem],
        totalCount: Int? = nil,
        unreadCount: Int,
        highCount: Int = 0,
        processingCount: Int = 0,
        latestTime: String,
        preview: String,
        isAllGroup: Bool
    ) {
        self.key = key
        self.name = name
        self.items = items
        self.totalCount = totalCount ?? items.count
        self.unreadCount = unreadCount
        self.highCount = highCount
        self.processingCount = processingCount
        self.latestTime = latestTime
        self.preview = preview
        self.isAllGroup = isAllGroup
    }

    public static func fromSummary(_ s: ServerGroupSummary, items: [VaultItem] = []) -> ConversationGroup {
        ConversationGroup(
            key: s.key,
            name: s.name,
            items: items,
            totalCount: s.count,
            unreadCount: s.unreadCount,
            highCount: s.highCount,
            processingCount: s.processingCount,
            latestTime: s.latestTime,
            preview: s.preview,
            isAllGroup: s.isAllGroup
        )
    }

    public static func buildGroups(from items: [VaultItem]) -> [ConversationGroup] {
        var bucket: [String: [VaultItem]] = [:]
        var orderKeys: [String] = []
        for item in items {
            let key = item.groupName
            if bucket[key] == nil { orderKeys.append(key) }
            bucket[key, default: []].append(item)
        }
        let built: [ConversationGroup] = orderKeys.compactMap { key in
            guard let list = bucket[key], !list.isEmpty else { return nil }
            let unread = list.filter { !$0.isRead }.count
            let high = list.filter { $0.importance == "high" }.count
            let proc = list.filter { $0.isProcessing }.count
            let latest = list.max(by: { $0.createdAt < $1.createdAt }) ?? list[0]
            let preview = latest.title.isEmpty ? latest.summary : latest.title
            return ConversationGroup(
                key: key,
                name: key,
                items: list,
                totalCount: list.count,
                unreadCount: unread,
                highCount: high,
                processingCount: proc,
                latestTime: latest.createdAt,
                preview: preview,
                isAllGroup: false
            )
        }
        return built.sorted { $0.latestTime > $1.latestTime }
    }

    public static func makeAllGroup(from items: [VaultItem]) -> ConversationGroup {
        let unread = items.filter { !$0.isRead }.count
        let latest = items.max(by: { $0.createdAt < $1.createdAt })
        return ConversationGroup(
            key: allKey,
            name: "全部汇总",
            items: items,
            totalCount: items.count,
            unreadCount: unread,
            latestTime: latest?.createdAt ?? "",
            preview: latest?.title ?? "汇总所有项目的关键信息",
            isAllGroup: true
        )
    }
}

public struct VaultStats: Codable, Sendable {
    public let today: String
    public let totalUseful: Int
    public let totalNoise: Int
    public let todayUseful: Int
    public let highPriority: Int
    public let unreadUseful: Int
    public let processingCount: Int
    public let pendingTodos: Int
    public let totalTokens: Int
    public let byCategory: [String: Int]
    public let bySource: [String: Int]

    enum CodingKeys: String, CodingKey {
        case today
        case totalUseful = "total_useful"
        case totalNoise = "total_noise"
        case todayUseful = "today_useful"
        case highPriority = "high_priority"
        case unreadUseful = "unread_useful"
        case processingCount = "processing_count"
        case pendingTodos = "pending_todos"
        case totalTokens = "total_tokens"
        case byCategory = "by_category"
        case bySource = "by_source"
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        today = (try? c.decode(String.self, forKey: .today)) ?? ""
        totalUseful = (try? c.decode(Int.self, forKey: .totalUseful)) ?? 0
        totalNoise = (try? c.decode(Int.self, forKey: .totalNoise)) ?? 0
        todayUseful = (try? c.decode(Int.self, forKey: .todayUseful)) ?? 0
        highPriority = (try? c.decode(Int.self, forKey: .highPriority)) ?? 0
        unreadUseful = (try? c.decode(Int.self, forKey: .unreadUseful)) ?? 0
        processingCount = (try? c.decode(Int.self, forKey: .processingCount)) ?? 0
        pendingTodos = (try? c.decode(Int.self, forKey: .pendingTodos)) ?? 0
        totalTokens = (try? c.decode(Int.self, forKey: .totalTokens)) ?? 0
        byCategory = (try? c.decode([String: Int].self, forKey: .byCategory)) ?? [:]
        bySource = (try? c.decode([String: Int].self, forKey: .bySource)) ?? [:]
    }

    public var signature: String {
        "\(totalUseful)|\(totalNoise)|\(unreadUseful)|\(processingCount)|\(pendingTodos)"
    }
}

public struct TodoEntry: Codable, Identifiable, Hashable, Sendable {
    public let id: String
    public let itemID: String
    public let itemTitle: String
    public let groupKey: String
    public let appName: String
    public let importance: String
    public let categoryLabel: String
    public let createdAt: String
    public let action: String
    public var completed: Bool

    enum CodingKeys: String, CodingKey {
        case id, importance, action, completed
        case itemID = "item_id"
        case itemTitle = "item_title"
        case groupKey = "group_key"
        case appName = "app_name"
        case categoryLabel = "category_label"
        case createdAt = "created_at"
    }
}

public struct TodosResponse: Codable, Sendable {
    public let total: Int
    public let pendingCount: Int
    public let todos: [TodoEntry]

    enum CodingKeys: String, CodingKey {
        case total, todos
        case pendingCount = "pending_count"
    }
}

public struct CodeEntry: Codable, Identifiable, Hashable, Sendable {
    public let id: String
    public let itemID: String
    public let code: String
    public let codeType: String
    public let title: String
    public let summary: String
    public let appName: String
    public let sender: String
    public let groupKey: String
    public let locations: [String]
    public let isHandled: Bool
    public let createdAt: String

    enum CodingKeys: String, CodingKey {
        case id, code, title, summary, sender, locations
        case itemID = "item_id"
        case codeType = "code_type"
        case appName = "app_name"
        case groupKey = "group_key"
        case isHandled = "is_handled"
        case createdAt = "created_at"
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        itemID = (try? c.decode(String.self, forKey: .itemID)) ?? ""
        code = (try? c.decode(String.self, forKey: .code)) ?? ""
        codeType = (try? c.decode(String.self, forKey: .codeType)) ?? "pickup"
        title = (try? c.decode(String.self, forKey: .title)) ?? ""
        summary = (try? c.decode(String.self, forKey: .summary)) ?? ""
        appName = (try? c.decode(String.self, forKey: .appName)) ?? ""
        sender = (try? c.decode(String.self, forKey: .sender)) ?? ""
        groupKey = (try? c.decode(String.self, forKey: .groupKey)) ?? ""
        locations = (try? c.decode([String].self, forKey: .locations)) ?? []
        isHandled = (try? c.decode(Bool.self, forKey: .isHandled)) ?? false
        createdAt = (try? c.decode(String.self, forKey: .createdAt)) ?? ""
    }
}

public struct DecisionEntry: Codable, Identifiable, Hashable, Sendable {
    public let id: String
    public let itemID: String
    public let title: String
    public let summary: String
    public let groupKey: String
    public let importance: String
    public let isHandled: Bool
    public let createdAt: String

    enum CodingKeys: String, CodingKey {
        case id, title, summary, importance
        case itemID = "item_id"
        case groupKey = "group_key"
        case isHandled = "is_handled"
        case createdAt = "created_at"
    }
}

public struct ScheduleEntry: Codable, Identifiable, Hashable, Sendable {
    public let id: String
    public let itemID: String
    public let title: String
    public let summary: String
    public let dates: [String]
    public let locations: [String]
    public let appName: String
    public let groupKey: String
    public let importance: String
    public let createdAt: String

    enum CodingKeys: String, CodingKey {
        case id, title, summary, dates, locations, importance
        case itemID = "item_id"
        case appName = "app_name"
        case groupKey = "group_key"
        case createdAt = "created_at"
    }
}

public struct CodesAndSchedulesResponse: Codable, Sendable {
    public let pickupCodes: [CodeEntry]
    public let orderCodes: [CodeEntry]
    public let codes: [CodeEntry]
    public let decisions: [DecisionEntry]
    public let schedules: [ScheduleEntry]

    enum CodingKeys: String, CodingKey {
        case codes, decisions, schedules
        case pickupCodes = "pickup_codes"
        case orderCodes = "order_codes"
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        codes = (try? c.decode([CodeEntry].self, forKey: .codes)) ?? []
        pickupCodes = (try? c.decode([CodeEntry].self, forKey: .pickupCodes)) ?? codes
        orderCodes = (try? c.decode([CodeEntry].self, forKey: .orderCodes)) ?? []
        decisions = (try? c.decode([DecisionEntry].self, forKey: .decisions)) ?? []
        schedules = (try? c.decode([ScheduleEntry].self, forKey: .schedules)) ?? []
    }
}

public struct ChatMessage: Identifiable, Hashable, Sendable {
    public enum Role: String, Codable, Sendable {
        case user
        case assistant
    }

    public let id: String
    public let role: Role
    public var content: String
    public let createdAtText: String
    public var isPending: Bool

    public init(
        id: String = UUID().uuidString,
        role: Role,
        content: String,
        createdAtText: String = "",
        isPending: Bool = false
    ) {
        self.id = id
        self.role = role
        self.content = content
        self.createdAtText = createdAtText
        self.isPending = isPending
    }
}

public struct ServerChatMessage: Codable, Sendable {
    public let id: String
    public let groupKey: String
    public let role: String
    public let content: String
    public let createdAt: String

    enum CodingKeys: String, CodingKey {
        case id, role, content
        case groupKey = "group_key"
        case createdAt = "created_at"
    }

    public func toChatMessage() -> ChatMessage {
        ChatMessage(
            id: id,
            role: role == "user" ? .user : .assistant,
            content: content,
            createdAtText: createdAt,
            isPending: false
        )
    }
}

public struct ChatHistoryResponse: Codable, Sendable {
    public let groupKey: String
    public let messages: [ServerChatMessage]

    enum CodingKeys: String, CodingKey {
        case messages
        case groupKey = "group_key"
    }
}

public enum ChatStreamEvent: Sendable {
    case meta(matchedCount: Int, usedCount: Int)
    case delta(String)
    case done(reply: String, tokensUsed: Int)
    case error(String)
}

public struct UpdateItemPayload: Sendable {
    public var title: String?
    public var summary: String?
    public var appName: String?
    public var projectName: String?
    public var sender: String?
    public var category: String?
    public var importance: String?
    public var isNoise: Bool?
    public var isRead: Bool?
    public var actionItems: [String]?
    public var completedActions: [String]?
    public var toggleAction: String?

    public init(
        title: String? = nil,
        summary: String? = nil,
        appName: String? = nil,
        projectName: String? = nil,
        sender: String? = nil,
        category: String? = nil,
        importance: String? = nil,
        isNoise: Bool? = nil,
        isRead: Bool? = nil,
        actionItems: [String]? = nil,
        completedActions: [String]? = nil,
        toggleAction: String? = nil
    ) {
        self.title = title
        self.summary = summary
        self.appName = appName
        self.projectName = projectName
        self.sender = sender
        self.category = category
        self.importance = importance
        self.isNoise = isNoise
        self.isRead = isRead
        self.actionItems = actionItems
        self.completedActions = completedActions
        self.toggleAction = toggleAction
    }

    public func toDictionary() -> [String: Any] {
        var dict: [String: Any] = [:]
        if let title { dict["title"] = title }
        if let summary { dict["summary"] = summary }
        if let appName { dict["app_name"] = appName }
        if let projectName { dict["project_name"] = projectName }
        if let sender { dict["sender"] = sender }
        if let category { dict["category"] = category }
        if let importance { dict["importance"] = importance }
        if let isNoise { dict["is_noise"] = isNoise }
        if let isRead { dict["is_read"] = isRead }
        if let actionItems { dict["action_items"] = actionItems }
        if let completedActions { dict["completed_actions"] = completedActions }
        if let toggleAction { dict["toggle_action"] = toggleAction }
        return dict
    }
}

public struct UpdateItemResponse: Codable, Sendable {
    public let ok: Bool
    public let item: VaultItem
}

// MARK: - Widget & Offline Queue Models

public struct WidgetSnapshot: Codable, Sendable {
    public let updatedAt: Date
    public let unreadCount: Int
    public let pendingTodoCount: Int
    public let topTodos: [TodoEntry]
    public let topCodes: [CodeEntry]
    public let latestHighTitle: String?

    public init(
        updatedAt: Date = Date(),
        unreadCount: Int = 0,
        pendingTodoCount: Int = 0,
        topTodos: [TodoEntry] = [],
        topCodes: [CodeEntry] = [],
        latestHighTitle: String? = nil
    ) {
        self.updatedAt = updatedAt
        self.unreadCount = unreadCount
        self.pendingTodoCount = pendingTodoCount
        self.topTodos = topTodos
        self.topCodes = topCodes
        self.latestHighTitle = latestHighTitle
    }
}

public struct PendingIngestPayload: Codable, Identifiable, Sendable {
    public let id: String
    public let source: String
    public let appName: String
    public let sender: String
    public let content: String
    public let imageBase64: String?
    public let createdAt: Date

    public init(
        id: String = UUID().uuidString,
        source: String,
        appName: String = "",
        sender: String = "",
        content: String,
        imageData: Data? = nil,
        createdAt: Date = Date()
    ) {
        self.id = id
        self.source = source
        self.appName = appName
        self.sender = sender
        self.content = content
        self.imageBase64 = imageData?.base64EncodedString()
        self.createdAt = createdAt
    }

    public var decodedImageData: Data? {
        guard let imageBase64 else { return nil }
        return Data(base64Encoded: imageBase64)
    }
}

// MARK: - Filter State

public enum TimePreset: String, CaseIterable, Identifiable, Sendable {
    case all = "all"
    case today = "0"
    case threeDays = "2"
    case sevenDays = "6"
    case thirtyDays = "29"

    public var id: String { rawValue }

    public var label: String {
        switch self {
        case .all: return "全部"
        case .today: return "今天"
        case .threeDays: return "3天"
        case .sevenDays: return "7天"
        case .thirtyDays: return "30天"
        }
    }

    public var daysOffset: Int? {
        switch self {
        case .all: return nil
        case .today: return 0
        case .threeDays: return 2
        case .sevenDays: return 6
        case .thirtyDays: return 29
        }
    }
}

public enum ReadStatusFilter: String, CaseIterable, Identifiable, Sendable {
    case all = ""
    case unread = "unread"
    case read = "read"

    public var id: String { rawValue }

    public var label: String {
        switch self {
        case .all: return "全部"
        case .unread: return "仅未读"
        case .read: return "已读"
        }
    }
}

public struct VaultFilter: Equatable, Sendable {
    public var query: String = ""
    public var category: String = ""
    public var source: String = ""
    public var importance: String = ""
    public var dateFrom: String = ""
    public var dateTo: String = ""
    public var readStatus: ReadStatusFilter = .all
    public var status: String = ""
    public var hasTodos: Bool = false
    public var includeNoise: Bool = false
    public var timePreset: TimePreset? = .all

    public init() {}

    public var hasActiveFilters: Bool {
        !category.isEmpty || !source.isEmpty || !importance.isEmpty
            || !dateFrom.isEmpty || !dateTo.isEmpty
            || readStatus != .all || !status.isEmpty || hasTodos || includeNoise
    }

    public var activeCount: Int {
        var n = 0
        if !category.isEmpty { n += 1 }
        if !source.isEmpty { n += 1 }
        if !importance.isEmpty { n += 1 }
        if !dateFrom.isEmpty || !dateTo.isEmpty { n += 1 }
        if readStatus != .all { n += 1 }
        if !status.isEmpty { n += 1 }
        if hasTodos { n += 1 }
        if includeNoise { n += 1 }
        return n
    }

    public mutating func applyTimePreset(_ preset: TimePreset, now: Date = Date()) {
        timePreset = preset
        guard let offset = preset.daysOffset else {
            dateFrom = ""
            dateTo = ""
            return
        }
        let cal = Calendar.current
        let start = cal.date(byAdding: .day, value: -offset, to: now) ?? now
        dateFrom = VaultDateFormat.dayString(from: start)
        dateTo = VaultDateFormat.dayString(from: now)
    }

    public mutating func reset() {
        self = VaultFilter()
    }

    public func toDictionary() -> [String: Any] {
        [
            "q": query,
            "category": category,
            "source": source,
            "importance": importance,
            "date_from": dateFrom,
            "date_to": dateTo,
            "read_status": readStatus.rawValue,
            "status": status,
            "has_todos": hasTodos,
            "include_noise": includeNoise,
        ]
    }
}

// MARK: - Option Catalogs

public struct VaultCatalog {
    public static let domains: [(code: String, label: String)] = [
        ("", "全部场景"),
        ("life", "生活日常"),
        ("dev", "AI / 开发"),
    ]

    public static let categories: [(code: String, label: String)] = [
        ("", "全部"),
        ("pickup", "取件码"),
        ("delivery", "快递订单"),
        ("finance", "账单财务"),
        ("schedule", "日程出行"),
        ("social", "人际消息"),
        ("memo", "备忘资料"),
        ("dev_blocked", "AI等决策"),
        ("dev_done", "开发完成"),
        ("dev_doc", "方案学习"),
    ]

    public static let editableCategories: [(code: String, label: String)] = [
        ("pickup", "取件 / 取餐码"),
        ("delivery", "快递 / 订单"),
        ("finance", "账单 / 财务"),
        ("schedule", "日程 / 出行"),
        ("social", "重要人际消息"),
        ("memo", "个人备忘 / 资料"),
        ("dev_blocked", "AI 等你决策"),
        ("dev_done", "开发进度 / 已完成"),
        ("dev_doc", "方案 / 审计 / 学习"),
        ("noise", "验证码 / 广告噪音"),
    ]

    public static let sources: [(code: String, label: String)] = [
        ("", "全部渠道"),
        ("notification", "iPhone 通知"),
        ("mac_notification", "Mac 通知"),
        ("message", "信息/短信"),
        ("email", "邮件"),
        ("note", "备忘录"),
        ("screenshot", "截图/图片"),
        ("clipboard", "剪贴板"),
        ("other", "其他"),
    ]

    public static let ingestSources: [(code: String, label: String)] = [
        ("notification", "iPhone 通知"),
        ("message", "信息/短信"),
        ("note", "备忘录"),
        ("screenshot", "截图/图片"),
        ("clipboard", "剪贴板"),
        ("email", "邮件"),
        ("mac_notification", "Mac 通知"),
        ("other", "其他"),
    ]

    public static let importances: [(code: String, label: String)] = [
        ("", "全部重要度"),
        ("high", "高优先"),
        ("medium", "中"),
        ("low", "低"),
    ]
}

// MARK: - API Responses

public struct HealthResponse: Codable, Sendable {
    public let status: String
    public let version: String?
    public let mode: String?
    public let model: String?
    public let time: String?
}

public struct LoginResponse: Codable, Sendable {
    public let ok: Bool
    public let username: String
    public let sessionToken: String

    enum CodingKeys: String, CodingKey {
        case ok, username
        case sessionToken = "session_token"
    }
}

public struct AuthCheckResponse: Codable, Sendable {
    public let ok: Bool
    public let username: String
    public let model: String?
}

public struct ChangePasswordResponse: Codable, Sendable {
    public let ok: Bool
    public let message: String
    public let username: String
    public let sessionToken: String

    enum CodingKeys: String, CodingKey {
        case ok, message, username
        case sessionToken = "session_token"
    }
}

public struct ItemsResponse: Codable, Sendable {
    public let total: Int
    public let hasMore: Bool
    public let items: [VaultItem]

    enum CodingKeys: String, CodingKey {
        case total, items
        case hasMore = "has_more"
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        total = (try? c.decode(Int.self, forKey: .total)) ?? 0
        items = (try? c.decode([VaultItem].self, forKey: .items)) ?? []
        hasMore = (try? c.decode(Bool.self, forKey: .hasMore)) ?? (items.count < total)
    }
}

public struct IngestResponse: Codable, Sendable {
    public let status: String
    public let item: VaultItem
}

public struct MarkReadResponse: Codable, Sendable {
    public let ok: Bool
    public let updated: Int
    public let isRead: Bool

    enum CodingKeys: String, CodingKey {
        case ok, updated
        case isRead = "is_read"
    }
}

public struct ChatResponse: Codable, Sendable {
    public let reply: String
    public let matchedCount: Int
    public let usedCount: Int
    public let tokensUsed: Int
    public let time: String

    enum CodingKeys: String, CodingKey {
        case reply, time
        case matchedCount = "matched_count"
        case usedCount = "used_count"
        case tokensUsed = "tokens_used"
    }
}

public struct APIErrorPayload: Codable, Sendable {
    public let detail: String?
}

// MARK: - Date Formatting Helpers

public enum VaultDateFormat {
    private static let dayFormatter: DateFormatter = {
        let f = DateFormatter()
        f.calendar = Calendar(identifier: .gregorian)
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd"
        return f
    }()

    public static func dayString(from date: Date) -> String {
        dayFormatter.string(from: date)
    }

    public static func date(fromDayString str: String) -> Date? {
        dayFormatter.date(from: str)
    }

    public static func shortDisplayTime(_ timestamp: String, now: Date = Date()) -> String {
        guard !timestamp.isEmpty else { return "" }
        let today = dayString(from: now)
        if timestamp.hasPrefix(today), timestamp.count >= 16 {
            let start = timestamp.index(timestamp.startIndex, offsetBy: 11)
            let end = timestamp.index(timestamp.startIndex, offsetBy: 16)
            return String(timestamp[start..<end])
        }
        if timestamp.count >= 16 {
            let start = timestamp.index(timestamp.startIndex, offsetBy: 5)
            let end = timestamp.index(timestamp.startIndex, offsetBy: 16)
            return String(timestamp[start..<end])
        }
        return timestamp
    }
}
