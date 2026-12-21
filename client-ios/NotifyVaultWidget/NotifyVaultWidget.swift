import SwiftUI
import WidgetKit

struct VaultWidgetEntry: TimelineEntry {
    let date: Date
    let snapshot: WidgetSnapshot
}

struct VaultWidgetProvider: TimelineProvider {
    func placeholder(in context: Context) -> VaultWidgetEntry {
        VaultWidgetEntry(
            date: Date(),
            snapshot: WidgetSnapshot(
                unreadCount: 3,
                pendingTodoCount: 2,
                topTodos: [
                    TodoEntry(
                        id: "sample-1",
                        itemID: "1",
                        itemTitle: "菜鸟驿站快递待取",
                        groupKey: "菜鸟驿站",
                        appName: "菜鸟驿站",
                        importance: "high",
                        categoryLabel: "快递与订单",
                        createdAt: "",
                        action: "今日 21:00 前取顺丰包裹",
                        completed: false
                    )
                ],
                topCodes: [
                    CodeEntry(
                        id: "code-1",
                        itemID: "1",
                        code: "8-3-4029",
                        title: "小区东门驿站",
                        summary: "",
                        appName: "菜鸟驿站",
                        sender: "菜鸟驿站",
                        groupKey: "菜鸟驿站",
                        locations: ["东门菜鸟驿站"],
                        createdAt: ""
                    )
                ]
            )
        )
    }

    func getSnapshot(in context: Context, completion: @escaping (VaultWidgetEntry) -> Void) {
        let snap = VaultOfflineCache.shared.loadWidgetSnapshot()
        completion(VaultWidgetEntry(date: Date(), snapshot: snap))
    }

    func getTimeline(in context: Context, completion: @escaping (Timeline<VaultWidgetEntry>) -> Void) {
        let snap = VaultOfflineCache.shared.loadWidgetSnapshot()
        let entry = VaultWidgetEntry(date: Date(), snapshot: snap)
        let nextRefresh = Calendar.current.date(byAdding: .minute, value: 15, to: Date()) ?? Date().addingTimeInterval(900)
        completion(Timeline(entries: [entry], policy: .after(nextRefresh)))
    }
}

struct NotifyVaultWidgetView: View {
    @Environment(\.widgetFamily) private var family
    let entry: VaultWidgetEntry

    var body: some View {
        switch family {
        case .accessoryRectangular:
            lockScreenView
        case .systemMedium:
            mediumView
        default:
            smallView
        }
    }

    private var smallView: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text("信息库")
                    .font(.caption.weight(.bold))
                    .foregroundStyle(VaultTheme.greenDark)
                Spacer()
                if entry.snapshot.unreadCount > 0 {
                    Text("\(entry.snapshot.unreadCount) 未读")
                        .font(.caption2.weight(.semibold))
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(VaultTheme.danger.opacity(0.14), in: Capsule())
                        .foregroundStyle(VaultTheme.danger)
                }
            }

            if let firstCode = entry.snapshot.topCodes.first {
                VStack(alignment: .leading, spacing: 2) {
                    Text("最新取件/单号")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                    Text(firstCode.code)
                        .font(.system(.headline, design: .monospaced).weight(.bold))
                        .foregroundStyle(VaultTheme.greenDark)
                        .lineLimit(1)
                    Text(firstCode.title)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            } else if let firstTodo = entry.snapshot.topTodos.first {
                VStack(alignment: .leading, spacing: 2) {
                    Text("待办 (\(entry.snapshot.pendingTodoCount))")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                    Text(firstTodo.action)
                        .font(.caption.weight(.medium))
                        .lineLimit(3)
                }
            } else {
                Spacer()
                Text("暂无紧急待办")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Spacer(minLength: 0)
            Text("待办 \(entry.snapshot.pendingTodoCount) · 单号 \(entry.snapshot.topCodes.count)")
                .font(.caption2)
                .foregroundStyle(.tertiary)
        }
        .containerBackground(.fill.tertiary, for: .widget)
    }

    private var mediumView: some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Text("待办事项")
                        .font(.caption.weight(.bold))
                        .foregroundStyle(VaultTheme.greenDark)
                    Spacer()
                    Text("\(entry.snapshot.pendingTodoCount)")
                        .font(.caption2.weight(.bold))
                        .foregroundStyle(.secondary)
                }
                if entry.snapshot.topTodos.isEmpty {
                    Text("全部待办已完成")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                } else {
                    ForEach(entry.snapshot.topTodos.prefix(3)) { todo in
                        HStack(spacing: 5) {
                            Circle()
                                .fill(todo.importance == "high" ? VaultTheme.danger : VaultTheme.green)
                                .frame(width: 5, height: 5)
                            Text(todo.action)
                                .font(.caption2)
                                .lineLimit(1)
                        }
                    }
                }
                Spacer(minLength: 0)
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            Divider()

            VStack(alignment: .leading, spacing: 6) {
                Text("取件码 / 单号")
                    .font(.caption.weight(.bold))
                    .foregroundStyle(VaultTheme.greenDark)
                if entry.snapshot.topCodes.isEmpty {
                    Text("暂无取件码")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                } else {
                    ForEach(entry.snapshot.topCodes.prefix(2)) { c in
                        VStack(alignment: .leading, spacing: 1) {
                            Text(c.code)
                                .font(.system(.subheadline, design: .monospaced).weight(.bold))
                                .foregroundStyle(VaultTheme.greenDark)
                                .lineLimit(1)
                            Text(c.title)
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        }
                    }
                }
                Spacer(minLength: 0)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .containerBackground(.fill.tertiary, for: .widget)
    }

    private var lockScreenView: some View {
        VStack(alignment: .leading, spacing: 2) {
            if let code = entry.snapshot.topCodes.first {
                Text("取件码 \(code.code)")
                    .font(.headline)
                    .lineLimit(1)
                Text(code.title)
                    .font(.caption2)
                    .lineLimit(1)
            } else if let todo = entry.snapshot.topTodos.first {
                Text("待办(\(entry.snapshot.pendingTodoCount))")
                    .font(.caption2.weight(.semibold))
                Text(todo.action)
                    .font(.caption)
                    .lineLimit(2)
            } else {
                Text("关键信息库")
                    .font(.caption.weight(.semibold))
                Text("未读 \(entry.snapshot.unreadCount) 条")
                    .font(.caption2)
            }
        }
        .containerBackground(.clear, for: .widget)
    }
}

@main
struct NotifyVaultWidgetBundle: WidgetBundle {
    var body: some Widget {
        NotifyVaultWidget()
    }
}

struct NotifyVaultWidget: Widget {
    let kind = "NotifyVaultWidget"

    var body: some WidgetConfiguration {
        StaticConfiguration(kind: kind, provider: VaultWidgetProvider()) { entry in
            NotifyVaultWidgetView(entry: entry)
        }
        .configurationDisplayName("关键信息库速览")
        .description("在桌面或锁屏一眼查看最新取件码、紧急待办和未读消息数。")
        .supportedFamilies([.systemSmall, .systemMedium, .accessoryRectangular])
    }
}
