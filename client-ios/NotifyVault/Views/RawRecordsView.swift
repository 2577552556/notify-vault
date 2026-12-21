import SwiftUI
import UIKit

struct RawRecordsView: View {
    @EnvironmentObject private var store: VaultStore
    let groupKey: String

    @State private var copiedID: String?

    private var group: ConversationGroup {
        store.group(forKey: groupKey)
    }

    var body: some View {
        List {
            if group.items.isEmpty {
                ContentUnavailableView(
                    "暂无原始记录",
                    systemImage: "doc.plaintext",
                    description: Text("当前会话下没有可展示的原始文本记录。")
                )
                .listRowBackground(Color.clear)
            } else {
                ForEach(group.items) { item in
                    VStack(alignment: .leading, spacing: 8) {
                        HStack(alignment: .top) {
                            VStack(alignment: .leading, spacing: 2) {
                                Text("\(item.createdAt) · \(item.sourceLabel)")
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(.secondary)
                                if !item.appName.isEmpty || !item.sender.isEmpty {
                                    Text([item.appName, item.sender].filter { !$0.isEmpty }.joined(separator: " · "))
                                        .font(.subheadline.weight(.medium))
                                }
                            }
                            Spacer()
                            Button {
                                UIPasteboard.general.string = item.rawContent
                                copiedID = item.id
                                Task {
                                    try? await Task.sleep(for: .seconds(1.4))
                                    if copiedID == item.id { copiedID = nil }
                                }
                            } label: {
                                Text(copiedID == item.id ? "已复制" : "复制")
                                    .font(.caption.weight(.medium))
                                    .foregroundStyle(VaultTheme.green)
                            }
                            .buttonStyle(.plain)
                        }

                        FlowChipsLayout(spacing: 5) {
                            tagChip("分类: \(item.categoryLabel)")
                            tagChip("重要度: \(item.importance)")
                            if item.isNoise { tagChip("噪音") }
                            if !item.receivedAt.isEmpty { tagChip("原时间: \(item.receivedAt)") }
                        }

                        Text(item.rawContent.isEmpty ? "（无原始文本）" : item.rawContent)
                            .font(.system(.caption, design: .monospaced))
                            .textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(10)
                            .background(Color(uiColor: .tertiarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                    }
                    .padding(.vertical, 6)
                    .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                        Button(role: .destructive) {
                            Task { await store.deleteItem(id: item.id) }
                        } label: {
                            Label("删除", systemImage: "trash")
                        }
                    }
                }
            }
        }
        .listStyle(.insetGrouped)
        .navigationTitle(group.isAllGroup ? "完整原始记录" : "\(group.name) · 原文")
        .navigationBarTitleDisplayMode(.inline)
        .task(id: groupKey) {
            if group.items.isEmpty {
                await store.loadGroupItems(groupKey, reset: true)
            }
        }
        .refreshable {
            await store.loadGroupItems(groupKey, reset: true)
        }
    }

    private func tagChip(_ text: String) -> some View {
        Text(text)
            .font(.caption2)
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(Color(uiColor: .tertiarySystemFill), in: RoundedRectangle(cornerRadius: 4, style: .continuous))
            .foregroundStyle(.secondary)
    }
}
