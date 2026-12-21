import SwiftUI
import UIKit

/// Dedicated Actionable Hub: Checkable Todos (+ Apple Reminders), Pickup Codes (1-tap Copy), Schedules (+ Apple Calendar).
struct ActionHubView: View {
    @EnvironmentObject private var store: VaultStore
    @State private var segment = 0 // 0 = 待办, 1 = 取件码/单号, 2 = 日程
    @State private var showCompleted = false
    @State private var toastMessage: String?

    private var visibleTodos: [TodoEntry] {
        showCompleted ? store.todos : store.todos.filter { !$0.completed }
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                Picker("视图", selection: $segment) {
                    Text("待办 (\(store.todos.filter { !$0.completed }.count))").tag(0)
                    Text("单号/取件码 (\(store.codes.count))").tag(1)
                    Text("日程 (\(store.schedules.count))").tag(2)
                }
                .pickerStyle(.segmented)
                .padding(.horizontal, 14)
                .padding(.vertical, 10)
                .background(Color(uiColor: .secondarySystemGroupedBackground))

                Divider()

                Group {
                    if segment == 0 {
                        todosList
                    } else if segment == 1 {
                        codesList
                    } else {
                        schedulesList
                    }
                }
            }
            .overlay(alignment: .bottom) {
                if let toastMessage {
                    Text(toastMessage)
                        .font(.footnote.weight(.medium))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 14)
                        .padding(.vertical, 8)
                        .background(Color.black.opacity(0.82), in: Capsule())
                        .padding(.bottom, 16)
                        .transition(.move(edge: .bottom).combined(with: .opacity))
                }
            }
            .navigationTitle("行动中心")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                if segment == 0 {
                    ToolbarItem(placement: .topBarTrailing) {
                        Button(showCompleted ? "隐藏已完成" : "显示已完成") {
                            showCompleted.toggle()
                        }
                        .font(.subheadline)
                    }
                }
            }
            .task {
                await store.loadActionHub()
            }
        }
    }

    // MARK: - Todos Tab

    private var todosList: some View {
        List {
            if visibleTodos.isEmpty {
                ContentUnavailableView(
                    showCompleted ? "暂无待办事项" : "所有待办已清空",
                    systemImage: "checkmark.circle",
                    description: Text("AI 自动提取的待办会汇总在这里，支持勾选完成或一键写入苹果「提醒事项」。")
                )
                .listRowBackground(Color.clear)
            } else {
                ForEach(visibleTodos) { todo in
                    HStack(alignment: .top, spacing: 12) {
                        Button {
                            Task { await store.toggleAction(itemID: todo.itemID, actionText: todo.action) }
                        } label: {
                            Image(systemName: todo.completed ? "checkmark.circle.fill" : "circle")
                                .font(.title3)
                                .foregroundStyle(todo.completed ? VaultTheme.green : .secondary)
                        }
                        .buttonStyle(.plain)

                        VStack(alignment: .leading, spacing: 4) {
                            Text(todo.action)
                                .font(.subheadline.weight(.medium))
                                .strikethrough(todo.completed, color: .secondary)
                                .foregroundStyle(todo.completed ? .secondary : .primary)

                            HStack(spacing: 6) {
                                if todo.importance == "high" && !todo.completed {
                                    Text("高优先")
                                        .font(.caption2.weight(.semibold))
                                        .padding(.horizontal, 5)
                                        .padding(.vertical, 1)
                                        .background(Color.red.opacity(0.12), in: RoundedRectangle(cornerRadius: 4))
                                        .foregroundStyle(.red)
                                }
                                Text(todo.groupKey)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                Text("·")
                                    .foregroundStyle(.tertiary)
                                Text(VaultDateFormat.shortDisplayTime(todo.createdAt))
                                    .font(.caption)
                                    .foregroundStyle(.tertiary)
                            }
                        }

                        Spacer(minLength: 4)

                        Button {
                            Task {
                                let res = await CalendarExporter.addReminder(
                                    title: todo.action,
                                    notes: "来源：\(todo.groupKey) - \(todo.itemTitle)"
                                )
                                switch res {
                                case .success(let msg): showToast(msg)
                                case .failure(let err): showToast(err.localizedDescription)
                                }
                            }
                        } label: {
                            Image(systemName: "bell.badge.plus")
                                .font(.subheadline)
                                .foregroundStyle(VaultTheme.green)
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("添加到苹果提醒事项")
                    }
                    .padding(.vertical, 4)
                }
            }
        }
        .listStyle(.insetGrouped)
        .refreshable {
            await store.loadActionHub()
        }
    }

    // MARK: - Codes Tab

    private var codesList: some View {
        List {
            if store.codes.isEmpty {
                ContentUnavailableView(
                    "暂无取件码或单号",
                    systemImage: "shippingbox",
                    description: Text("快递取件码、订单号、车次/航班号会自动汇总在这里，点击即可一键复制。")
                )
                .listRowBackground(Color.clear)
            } else {
                ForEach(store.codes) { entry in
                    VStack(alignment: .leading, spacing: 8) {
                        HStack {
                            Text(entry.code)
                                .font(.system(.title3, design: .monospaced).weight(.bold))
                                .foregroundStyle(VaultTheme.greenDark)
                                .textSelection(.enabled)

                            Spacer()

                            Button {
                                UIPasteboard.general.string = entry.code
                                showToast("已复制：\(entry.code)")
                            } label: {
                                Label("复制", systemImage: "doc.on.doc")
                                    .font(.caption.weight(.semibold))
                                    .padding(.horizontal, 10)
                                    .padding(.vertical, 5)
                                    .background(VaultTheme.green.opacity(0.14), in: Capsule())
                                    .foregroundStyle(VaultTheme.greenDark)
                            }
                            .buttonStyle(.plain)
                        }

                        Text(entry.title)
                            .font(.subheadline.weight(.medium))

                        if !entry.locations.isEmpty {
                            Label(entry.locations.joined(separator: " / "), systemImage: "mappin.and.ellipse")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }

                        HStack {
                            Text(entry.groupKey)
                            Spacer()
                            Text(VaultDateFormat.shortDisplayTime(entry.createdAt))
                        }
                        .font(.caption2)
                        .foregroundStyle(.tertiary)
                    }
                    .padding(.vertical, 4)
                }
            }
        }
        .listStyle(.insetGrouped)
        .refreshable {
            await store.loadActionHub()
        }
    }

    // MARK: - Schedules Tab

    private var schedulesList: some View {
        List {
            if store.schedules.isEmpty {
                ContentUnavailableView(
                    "暂无日程提醒",
                    systemImage: "calendar",
                    description: Text("包含会议、预约、出行航班或时间约定的通知会汇总在这里，支持一键加入系统日历。")
                )
                .listRowBackground(Color.clear)
            } else {
                ForEach(store.schedules) { sched in
                    VStack(alignment: .leading, spacing: 6) {
                        HStack(alignment: .top) {
                            VStack(alignment: .leading, spacing: 3) {
                                Text(sched.title)
                                    .font(.subheadline.weight(.semibold))
                                if !sched.dates.isEmpty {
                                    Label(sched.dates.joined(separator: "、"), systemImage: "clock")
                                        .font(.caption.weight(.medium))
                                        .foregroundStyle(VaultTheme.greenDark)
                                }
                            }
                            Spacer()
                            Button {
                                Task {
                                    let res = await CalendarExporter.addCalendarEvent(
                                        title: sched.title,
                                        dateHint: sched.dates.first,
                                        location: sched.locations.first,
                                        notes: sched.summary
                                    )
                                    switch res {
                                    case .success(let msg): showToast(msg)
                                    case .failure(let err): showToast(err.localizedDescription)
                                    }
                                }
                            } label: {
                                Label("加日历", systemImage: "calendar.badge.plus")
                                    .font(.caption.weight(.semibold))
                                    .padding(.horizontal, 9)
                                    .padding(.vertical, 5)
                                    .background(Color.blue.opacity(0.12), in: Capsule())
                                    .foregroundStyle(.blue)
                            }
                            .buttonStyle(.plain)
                        }

                        if !sched.summary.isEmpty {
                            Text(sched.summary)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }

                        if !sched.locations.isEmpty {
                            Label(sched.locations.joined(separator: " / "), systemImage: "mappin")
                                .font(.caption2)
                                .foregroundStyle(.tertiary)
                        }
                    }
                    .padding(.vertical, 4)
                }
            }
        }
        .listStyle(.insetGrouped)
        .refreshable {
            await store.loadActionHub()
        }
    }

    private func showToast(_ msg: String) {
        withAnimation { toastMessage = msg }
        Task {
            try? await Task.sleep(for: .seconds(1.8))
            withAnimation { toastMessage = nil }
        }
    }
}
