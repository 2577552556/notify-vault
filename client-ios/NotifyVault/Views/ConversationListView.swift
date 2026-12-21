import SwiftUI

struct ConversationListView: View {
    @EnvironmentObject private var store: VaultStore
    @State private var showFilterSheet = false
    @State private var searchText = ""
    @State private var searchDebounceTask: Task<Void, Never>?

    var body: some View {
        NavigationStack {
            List {
                if let banner = store.errorBanner {
                    Section {
                        HStack(spacing: 8) {
                            Image(systemName: "exclamationmark.triangle.fill")
                                .foregroundStyle(.orange)
                            Text(banner)
                                .font(.footnote)
                            Spacer()
                            Button("重试") {
                                Task { await store.refreshAll() }
                            }
                            .font(.footnote.weight(.medium))
                        }
                    }
                }

                if store.pendingQueueCount > 0 {
                    Section {
                        HStack(spacing: 8) {
                            Image(systemName: "icloud.and.arrow.up")
                                .foregroundStyle(VaultTheme.green)
                            Text("本地有 \(store.pendingQueueCount) 条离线待同步内容")
                                .font(.footnote)
                            Spacer()
                            Button("立即上传") {
                                Task { await store.flushPendingIngests() }
                            }
                            .font(.footnote.weight(.semibold))
                            .foregroundStyle(VaultTheme.green)
                        }
                    }
                }

                // Quick triage filter pills (replaces buried filter drawer!)
                Section {
                    quickFilterStrip
                }
                .listRowInsets(EdgeInsets(top: 6, leading: 12, bottom: 6, trailing: 12))
                .listRowSeparator(.hidden)

                Section {
                    NavigationLink(value: ConversationGroup.allKey) {
                        ConversationRowView(group: store.allGroup)
                    }
                    .swipeActions(edge: .trailing) {
                        if store.allGroup.unreadCount > 0 {
                            Button("全部已读") {
                                Task { await store.markGroupRead(ConversationGroup.allKey) }
                            }
                            .tint(VaultTheme.green)
                        }
                    }

                    ForEach(store.groups) { group in
                        NavigationLink(value: group.key) {
                            ConversationRowView(group: group)
                        }
                        .swipeActions(edge: .trailing) {
                            if group.unreadCount > 0 {
                                Button("标为已读") {
                                    Task { await store.markGroupRead(group.key) }
                                }
                                .tint(VaultTheme.green)
                            }
                        }
                    }
                } footer: {
                    if store.allGroup.totalCount > 0 {
                        HStack {
                            Text("\(store.groups.count) 个项目 · 共 \(store.allGroup.totalCount) 条记录")
                            Spacer()
                            if let proc = store.stats?.processingCount, proc > 0 {
                                Text("AI 提取中 \(proc) 条")
                                    .foregroundStyle(VaultTheme.green)
                            } else if let unread = store.stats?.unreadUseful, unread > 0 {
                                Text("未读 \(unread) 条")
                            }
                        }
                        .font(.caption)
                    }
                }
            }
            .listStyle(.plain)
            .overlay {
                if store.isLoadingGroups && store.groups.isEmpty && store.allGroup.totalCount == 0 {
                    ProgressView("正在同步关键信息...")
                } else if !store.isLoadingGroups && store.groups.isEmpty && store.allGroup.totalCount == 0 {
                    ContentUnavailableView {
                        Label("暂无记录", systemImage: "tray")
                    } description: {
                        Text(store.filter.hasActiveFilters || !store.filter.query.isEmpty
                             ? "当前筛选条件下没有匹配记录，可放宽筛选后重试。"
                             : "点击「录入」添加文本/截图，或去「我的」发送一条测试通知体验效果。")
                    } actions: {
                        if store.filter.hasActiveFilters || !store.filter.query.isEmpty {
                            Button("重置筛选") {
                                searchText = ""
                                store.filter.reset()
                                Task { await store.loadGroups() }
                            }
                            .buttonStyle(.borderedProminent)
                            .tint(VaultTheme.green)
                        } else {
                            Button("发送一条测试通知") {
                                Task { _ = try? await store.sendTestIngest() }
                            }
                            .buttonStyle(.borderedProminent)
                            .tint(VaultTheme.green)
                        }
                    }
                }
            }
            .navigationTitle("关键信息库")
            .navigationBarTitleDisplayMode(.inline)
            .searchable(text: $searchText, prompt: "全文搜索项目、单号、发件人、关键词")
            .onChange(of: searchText) { _, newValue in
                searchDebounceTask?.cancel()
                searchDebounceTask = Task {
                    try? await Task.sleep(for: .milliseconds(320))
                    guard !Task.isCancelled else { return }
                    store.filter.query = newValue.trimmingCharacters(in: .whitespacesAndNewlines)
                    await store.loadGroups()
                }
            }
            .refreshable {
                await store.refreshAll()
            }
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    NavigationLink {
                        RawRecordsView(groupKey: ConversationGroup.allKey)
                    } label: {
                        Image(systemName: "doc.plaintext")
                    }
                    .accessibilityLabel("原始记录")
                }

                ToolbarItemGroup(placement: .topBarTrailing) {
                    if store.unreadBadgeCount > 0 {
                        Button {
                            Task { await store.markAllRead() }
                        } label: {
                            Image(systemName: "checkmark.circle")
                        }
                        .accessibilityLabel("全部标为已读")
                    }

                    Button {
                        showFilterSheet = true
                    } label: {
                        Image(systemName: store.filter.hasActiveFilters
                              ? "line.3.horizontal.decrease.circle.fill"
                              : "line.3.horizontal.decrease.circle")
                            .foregroundStyle(store.filter.hasActiveFilters ? VaultTheme.green : .primary)
                    }
                    .accessibilityLabel("高级筛选")
                }
            }
            .navigationDestination(for: String.self) { groupKey in
                ConversationDetailView(groupKey: groupKey)
            }
            .sheet(isPresented: $showFilterSheet) {
                FilterSheetView(filter: store.filter) { updated in
                    store.filter = updated
                    Task { await store.loadGroups() }
                }
            }
        }
    }

    private var quickFilterStrip: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                quickChip(
                    title: "全部",
                    active: !store.filter.hasActiveFilters
                ) {
                    let q = store.filter.query
                    store.filter.reset()
                    store.filter.query = q
                    Task { await store.loadGroups() }
                }

                quickChip(
                    title: "仅未读",
                    active: store.filter.readStatus == .unread
                ) {
                    store.filter.readStatus = store.filter.readStatus == .unread ? .all : .unread
                    Task { await store.loadGroups() }
                }

                quickChip(
                    title: "高优先",
                    active: store.filter.importance == "high"
                ) {
                    store.filter.importance = store.filter.importance == "high" ? "" : "high"
                    Task { await store.loadGroups() }
                }

                quickChip(
                    title: "含待办",
                    active: store.filter.hasTodos
                ) {
                    store.filter.hasTodos.toggle()
                    Task { await store.loadGroups() }
                }

                if (store.stats?.processingCount ?? 0) > 0 || store.filter.status == "processing" {
                    quickChip(
                        title: "AI 提取中",
                        active: store.filter.status == "processing"
                    ) {
                        store.filter.status = store.filter.status == "processing" ? "" : "processing"
                        Task { await store.loadGroups() }
                    }
                }
            }
        }
    }

    private func quickChip(title: String, active: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.caption.weight(active ? .semibold : .medium))
                .padding(.horizontal, 11)
                .padding(.vertical, 6)
                .background(
                    active ? VaultTheme.green.opacity(0.16) : Color(uiColor: .tertiarySystemFill),
                    in: Capsule()
                )
                .foregroundStyle(active ? VaultTheme.greenDark : .secondary)
        }
        .buttonStyle(.plain)
    }
}

private struct ConversationRowView: View {
    let group: ConversationGroup

    var body: some View {
        HStack(spacing: 12) {
            ZStack(alignment: .topTrailing) {
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(VaultTheme.avatarColor(for: group.name, isAllGroup: group.isAllGroup))
                    .frame(width: 46, height: 46)
                    .overlay(
                        Text(group.avatarCharacter)
                            .font(.system(size: 18, weight: .bold))
                            .foregroundStyle(.white)
                    )

                if group.unreadCount > 0 {
                    Text(group.unreadCount > 99 ? "99+" : "\(group.unreadCount)")
                        .font(.system(size: 10, weight: .bold))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 5)
                        .frame(minWidth: 18, minHeight: 18)
                        .background(VaultTheme.danger, in: Capsule())
                        .overlay(
                            Capsule().stroke(Color(uiColor: .systemBackground), lineWidth: 1.5)
                        )
                        .offset(x: 6, y: -6)
                }
            }
            .padding(.vertical, 2)

            VStack(alignment: .leading, spacing: 4) {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text(group.name)
                        .font(.system(size: 16, weight: .medium))
                        .foregroundStyle(.primary)
                        .lineLimit(1)

                    if !group.isAllGroup {
                        Text("(\(group.totalCount))")
                            .font(.caption)
                            .foregroundStyle(.tertiary)
                    }

                    if group.processingCount > 0 {
                        ProgressView()
                            .controlSize(.mini)
                    }

                    Spacer(minLength: 4)

                    Text(VaultDateFormat.shortDisplayTime(group.latestTime))
                        .font(.caption2)
                        .foregroundStyle(.tertiary)
                }

                Text(group.preview)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
        }
        .padding(.vertical, 3)
    }
}
