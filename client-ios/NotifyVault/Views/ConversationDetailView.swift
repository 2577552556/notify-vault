import SwiftUI
import UIKit

/// Decoupled Conversation Detail:
/// - Tab 0 ("归档记录"): Compact expandable cards, unread divider & scroll-to-first-unread (never wipes unread silently), pagination.
/// - Tab 1 ("AI 助手"): Persistent server chat history + SSE live streaming + Markdown rendering.
struct ConversationDetailView: View {
    @EnvironmentObject private var store: VaultStore
    let groupKey: String

    @State private var mode = 0 // 0 = 归档记录, 1 = AI 助手
    @State private var editingItem: VaultItem?
    @State private var inputText = ""
    @State private var didInitialScroll = false
    @FocusState private var isInputFocused: Bool

    private var group: ConversationGroup {
        store.group(forKey: groupKey)
    }

    private var items: [VaultItem] {
        store.items(forGroup: groupKey)
    }

    private var isLoadingGroup: Bool {
        store.loadingGroupKeys.contains(groupKey)
    }

    private var hasMore: Bool {
        store.hasMoreByGroup[groupKey] ?? false
    }

    private var messages: [ChatMessage] {
        store.messages(forGroup: groupKey)
    }

    private var isSending: Bool {
        store.sendingChatGroups.contains(groupKey)
    }

    private let quickPrompts: [(label: String, prompt: String)] = [
        ("总结重点", "请总结本会话里的全部核心内容和重点事项"),
        ("提取待办", "提取本会话里所有需要我跟进的待办和日程"),
        ("单号与金额", "梳理本会话涉及的所有金额、单号、地点和时间"),
    ]

    var body: some View {
        VStack(spacing: 0) {
            Picker("模式", selection: $mode) {
                Text("归档记录 (\(group.totalCount))").tag(0)
                Text("AI 助手\(messages.isEmpty ? "" : " (\(messages.count))")").tag(1)
            }
            .pickerStyle(.segmented)
            .padding(.horizontal, 14)
            .padding(.vertical, 8)
            .background(Color(uiColor: .secondarySystemGroupedBackground))

            Divider()

            if mode == 0 {
                recordsPane
            } else {
                aiChatPane
            }
        }
        .navigationTitle(group.isAllGroup ? "全部汇总" : group.name)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Menu {
                    if group.unreadCount > 0 {
                        Button {
                            Task { await store.markGroupRead(groupKey) }
                        } label: {
                            Label("本会话全部已读", systemImage: "checkmark.circle")
                        }
                    }

                    NavigationLink {
                        RawRecordsView(groupKey: groupKey)
                    } label: {
                        Label("查看未整理原文", systemImage: "doc.plaintext")
                    }

                    if !messages.isEmpty {
                        Button(role: .destructive) {
                            Task { await store.clearDialog(forGroup: groupKey) }
                        } label: {
                            Label("清空 AI 对话历史", systemImage: "trash")
                        }
                    }
                } label: {
                    Image(systemName: "ellipsis.circle")
                }
            }
        }
        .sheet(item: $editingItem) { item in
            EditItemSheet(item: item)
        }
        .task(id: groupKey) {
            await withTaskGroup(of: Void.self) { tg in
                tg.addTask { await store.loadGroupItems(groupKey, reset: true) }
                tg.addTask { await store.loadChatHistory(forGroup: groupKey) }
            }
        }
    }

    // MARK: - Tab 0: Structured Inbox Records

    private var recordsPane: some View {
        VStack(spacing: 0) {
            if store.hasNewServerUpdates {
                Button {
                    Task {
                        store.hasNewServerUpdates = false
                        await store.loadGroupItems(groupKey, reset: true)
                    }
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: "arrow.down.circle.fill")
                        Text("有新归档或提取完成，点击刷新")
                            .font(.caption.weight(.semibold))
                    }
                    .foregroundStyle(.white)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 6)
                    .background(VaultTheme.green, in: Capsule())
                    .padding(.vertical, 8)
                }
                .buttonStyle(.plain)
            }

            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(spacing: 10) {
                        if isLoadingGroup && items.isEmpty {
                            ProgressView("正在加载记录...")
                                .padding(.top, 48)
                        } else if items.isEmpty {
                            ContentUnavailableView(
                                "当前会话暂无记录",
                                systemImage: "tray",
                                description: Text("可调整筛选条件或等待新消息同步进来。")
                            )
                            .padding(.top, 36)
                        } else {
                            // Unread summary bar (explicit user control instead of silent auto-read!)
                            let unreadCount = items.filter { !$0.isRead }.count
                            if unreadCount > 0 {
                                HStack {
                                    Text("当前有 \(unreadCount) 条未读，点击卡片展开即标已读")
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                    Spacer()
                                    Button("全部已读") {
                                        Task { await store.markGroupRead(groupKey) }
                                    }
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(VaultTheme.green)
                                }
                                .padding(.horizontal, 12)
                                .padding(.vertical, 8)
                                .background(VaultTheme.green.opacity(0.08), in: RoundedRectangle(cornerRadius: 10))
                            }

                            ForEach(items) { item in
                                ItemBubbleCard(
                                    item: item,
                                    compactByDefault: true,
                                    onToggleRead: {
                                        Task { await store.setItemsReadState(ids: [item.id], isRead: !item.isRead) }
                                    },
                                    onEdit: {
                                        editingItem = item
                                    },
                                    onRetry: {
                                        Task { await store.retryItem(id: item.id, groupKey: groupKey) }
                                    },
                                    onDelete: {
                                        Task { await store.deleteItem(id: item.id) }
                                    }
                                )
                                .id("item-\(item.id)")
                            }

                            if hasMore {
                                Button {
                                    Task { await store.loadGroupItems(groupKey, reset: false) }
                                } label: {
                                    HStack(spacing: 8) {
                                        if isLoadingGroup {
                                            ProgressView().controlSize(.small)
                                        }
                                        Text(isLoadingGroup ? "正在加载..." : "加载更早的记录")
                                            .font(.subheadline.weight(.medium))
                                    }
                                    .frame(maxWidth: .infinity)
                                    .padding(.vertical, 10)
                                    .background(Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 10))
                                }
                                .buttonStyle(.plain)
                                .disabled(isLoadingGroup)
                                .padding(.top, 4)
                            }
                        }
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 12)
                }
                .background(Color(uiColor: .systemGroupedBackground))
                .refreshable {
                    await store.loadGroupItems(groupKey, reset: true)
                }
                .onChange(of: items.count) { _, _ in
                    if !didInitialScroll, let firstUnread = items.last(where: { !$0.isRead }) {
                        didInitialScroll = true
                        DispatchQueue.main.async {
                            proxy.scrollTo("item-\(firstUnread.id)", anchor: .center)
                        }
                    }
                }
            }

            // Quick shortcut bar at bottom to jump straight into AI analysis
            HStack(spacing: 8) {
                Button {
                    mode = 1
                } label: {
                    HStack(spacing: 8) {
                        Image(systemName: "sparkles")
                            .foregroundStyle(VaultTheme.green)
                        Text("向 AI 提问或总结本会话...")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                        Spacer()
                        Text("打开 AI 助手")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(VaultTheme.green)
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 10)
                    .background(Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 10))
                }
                .buttonStyle(.plain)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .background(.bar)
        }
    }

    // MARK: - Tab 1: Persistent SSE Streaming AI Assistant

    private var aiChatPane: some View {
        VStack(spacing: 0) {
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(spacing: 14) {
                        if messages.isEmpty {
                            VStack(spacing: 10) {
                                Image(systemName: "sparkles")
                                    .font(.largeTitle)
                                    .foregroundStyle(VaultTheme.green)
                                Text("针对「\(group.isAllGroup ? "全部汇总" : group.name)」向 AI 提问")
                                    .font(.headline)
                                Text("基于本会话的 \(group.totalCount) 条归档记录回答，支持多端同步对话历史与实时流式输出。")
                                    .font(.footnote)
                                    .foregroundStyle(.secondary)
                                    .multilineTextAlignment(.center)
                            }
                            .padding(.horizontal, 24)
                            .padding(.top, 44)
                        } else {
                            ForEach(messages) { msg in
                                ChatBubbleRow(message: msg)
                                    .id("msg-\(msg.id)")
                            }
                        }

                        Color.clear
                            .frame(height: 4)
                            .id("chat-bottom")
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 14)
                }
                .background(Color(uiColor: .systemGroupedBackground))
                .scrollDismissesKeyboard(.interactively)
                .onAppear {
                    scrollToChatBottom(proxy: proxy, animated: false)
                }
                .onChange(of: messages.count) { _, _ in
                    scrollToChatBottom(proxy: proxy, animated: true)
                }
                .onChange(of: messages.last?.content) { _, _ in
                    scrollToChatBottom(proxy: proxy, animated: false)
                }
            }

            composerBar
        }
    }

    private var composerBar: some View {
        VStack(spacing: 8) {
            Divider()

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(quickPrompts, id: \.label) { qp in
                        Button {
                            Task { await send(text: qp.prompt) }
                        } label: {
                            Text(qp.label)
                                .font(.caption.weight(.medium))
                                .padding(.horizontal, 11)
                                .padding(.vertical, 6)
                                .background(Color(uiColor: .secondarySystemGroupedBackground), in: Capsule())
                                .overlay(
                                    Capsule().stroke(Color(uiColor: .separator).opacity(0.45), lineWidth: 0.7)
                                )
                        }
                        .buttonStyle(.plain)
                        .disabled(isSending)
                    }
                }
                .padding(.horizontal, 12)
            }

            HStack(alignment: .bottom, spacing: 8) {
                TextField("针对当前会话向 AI 提问...", text: $inputText, axis: .vertical)
                    .lineLimit(1...4)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 9)
                    .background(Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                    .focused($isInputFocused)

                Button {
                    let text = inputText
                    inputText = ""
                    Task { await send(text: text) }
                } label: {
                    Group {
                        if isSending {
                            ProgressView()
                                .tint(.white)
                                .controlSize(.small)
                        } else {
                            Text("发送")
                                .font(.subheadline.weight(.semibold))
                        }
                    }
                    .frame(minWidth: 54, minHeight: 38)
                }
                .buttonStyle(.borderedProminent)
                .tint(VaultTheme.green)
                .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                .disabled(isSending || inputText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
            .padding(.horizontal, 12)
            .padding(.bottom, 10)
        }
        .background(.bar)
    }

    private func send(text: String) async {
        isInputFocused = false
        await store.sendChat(groupKey: groupKey, message: text)
    }

    private func scrollToChatBottom(proxy: ScrollViewProxy, animated: Bool) {
        DispatchQueue.main.async {
            if animated {
                withAnimation(.easeOut(duration: 0.2)) {
                    proxy.scrollTo("chat-bottom", anchor: .bottom)
                }
            } else {
                proxy.scrollTo("chat-bottom", anchor: .bottom)
            }
        }
    }
}

private struct ChatBubbleRow: View {
    let message: ChatMessage

    private var isUser: Bool { message.role == .user }

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            if isUser {
                Spacer(minLength: 42)
                bubbleContent
                avatar
            } else {
                avatar
                bubbleContent
                Spacer(minLength: 20)
            }
        }
    }

    private var avatar: some View {
        RoundedRectangle(cornerRadius: 7, style: .continuous)
            .fill(isUser ? VaultTheme.linkBlue : VaultTheme.green)
            .frame(width: 34, height: 34)
            .overlay(
                Text(isUser ? "我" : "AI")
                    .font(.system(size: 12, weight: .bold))
                    .foregroundStyle(.white)
            )
    }

    private var bubbleContent: some View {
        VStack(alignment: .leading, spacing: 6) {
            if message.isPending {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text("正在流式整理回复...")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
            } else if isUser {
                Text(message.content)
                    .font(.subheadline)
                    .foregroundStyle(Color.black)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                MarkdownBlocksView(markdown: message.content, baseFont: .subheadline, textColor: .primary)
            }
        }
        .padding(.horizontal, 13)
        .padding(.vertical, 10)
        .background(
            isUser ? VaultTheme.userBubble : Color(uiColor: .secondarySystemGroupedBackground),
            in: RoundedRectangle(cornerRadius: 12, style: .continuous)
        )
        .shadow(color: .black.opacity(0.03), radius: 2, y: 1)
        .contextMenu {
            if !message.isPending && !message.content.isEmpty {
                Button {
                    UIPasteboard.general.string = message.content
                } label: {
                    Label("复制内容", systemImage: "doc.on.doc")
                }
            }
        }
    }
}
