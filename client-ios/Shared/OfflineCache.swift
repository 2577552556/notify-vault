import Foundation
#if canImport(WidgetKit)
import WidgetKit
#endif

/// Local disk cache for instant cold-start UI, WidgetKit data sharing, and offline ingest queueing.
public final class VaultOfflineCache: @unchecked Sendable {
    public static let shared = VaultOfflineCache()

    private let fm = FileManager.default
    private let encoder = JSONEncoder()
    private let decoder = JSONDecoder()

    private var baseDirectory: URL {
        if let groupURL = fm.containerURL(forSecurityApplicationGroupIdentifier: VaultCredentialsStore.appGroupID),
           fm.isWritableFile(atPath: groupURL.path) {
            let dir = groupURL.appendingPathComponent("VaultCache", isDirectory: true)
            try? fm.createDirectory(at: dir, withIntermediateDirectories: true)
            return dir
        }
        let caches = fm.urls(for: .cachesDirectory, in: .userDomainMask).first ?? fm.temporaryDirectory
        let dir = caches.appendingPathComponent("NotifyVaultCache", isDirectory: true)
        try? fm.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private func fileURL(_ name: String) -> URL {
        baseDirectory.appendingPathComponent(name)
    }

    private func write<T: Encodable>(_ value: T, to name: String) {
        guard let data = try? encoder.encode(value) else { return }
        try? data.write(to: fileURL(name), options: .atomic)
    }

    private func read<T: Decodable>(_ type: T.Type, from name: String) -> T? {
        guard let data = try? Data(contentsOf: fileURL(name)) else { return nil }
        return try? decoder.decode(type, from: data)
    }

    // MARK: - Cached Lists & Stats

    public func saveGroups(_ resp: GroupsResponse) {
        write(resp, to: "groups.json")
    }

    public func loadGroups() -> GroupsResponse? {
        read(GroupsResponse.self, from: "groups.json")
    }

    public func saveStats(_ stats: VaultStats) {
        write(stats, to: "stats.json")
    }

    public func loadStats() -> VaultStats? {
        read(VaultStats.self, from: "stats.json")
    }

    public func saveItems(_ items: [VaultItem], forGroup groupKey: String) {
        let safe = groupKey.data(using: .utf8)?.base64EncodedString()
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "+", with: "-") ?? "all"
        write(Array(items.prefix(80)), to: "items_\(safe.prefix(48)).json")
    }

    public func loadItems(forGroup groupKey: String) -> [VaultItem] {
        let safe = groupKey.data(using: .utf8)?.base64EncodedString()
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "+", with: "-") ?? "all"
        return read([VaultItem].self, from: "items_\(safe.prefix(48)).json") ?? []
    }

    public func saveTodos(_ todos: [TodoEntry]) {
        write(todos, to: "todos.json")
    }

    public func loadTodos() -> [TodoEntry] {
        read([TodoEntry].self, from: "todos.json") ?? []
    }

    public func saveCodesAndSchedules(_ resp: CodesAndSchedulesResponse) {
        write(resp, to: "codes_schedules.json")
    }

    public func loadCodesAndSchedules() -> CodesAndSchedulesResponse? {
        read(CodesAndSchedulesResponse.self, from: "codes_schedules.json")
    }

    // MARK: - Widget Snapshot

    public func saveWidgetSnapshot(_ snapshot: WidgetSnapshot) {
        write(snapshot, to: "widget_snapshot.json")
        #if canImport(WidgetKit)
        WidgetCenter.shared.reloadAllTimelines()
        #endif
    }

    public func loadWidgetSnapshot() -> WidgetSnapshot {
        read(WidgetSnapshot.self, from: "widget_snapshot.json") ?? WidgetSnapshot()
    }

    // MARK: - Offline Pending Ingest Queue

    public func loadPendingQueue() -> [PendingIngestPayload] {
        read([PendingIngestPayload].self, from: "pending_ingest_queue.json") ?? []
    }

    public func enqueuePending(_ payload: PendingIngestPayload) {
        var queue = loadPendingQueue()
        queue.append(payload)
        if queue.count > 30 {
            queue = Array(queue.suffix(30))
        }
        write(queue, to: "pending_ingest_queue.json")
    }

    public func removePending(id: String) {
        var queue = loadPendingQueue()
        queue.removeAll { $0.id == id }
        write(queue, to: "pending_ingest_queue.json")
    }

    public func clearAll() {
        let files = (try? fm.contentsOfDirectory(at: baseDirectory, includingPropertiesForKeys: nil)) ?? []
        for f in files where f.lastPathComponent != "pending_ingest_queue.json" {
            try? fm.removeItem(at: f)
        }
    }
}
