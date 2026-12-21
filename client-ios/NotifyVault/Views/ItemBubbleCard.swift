import SwiftUI
import UIKit

/// Compact, expandable Inbox Card with interactive todos, 1-tap entity copy, original image preview, EventKit export, and Edit support.
struct ItemBubbleCard: View {
    @EnvironmentObject private var store: VaultStore
    let item: VaultItem
    let compactByDefault: Bool
    let onToggleRead: () -> Void
    let onEdit: () -> Void
    let onRetry: () -> Void
    let onDelete: () -> Void

    @State private var isExpanded: Bool
    @State private var showRaw = false
    @State private var showDeleteConfirm = false
    @State private var showFullImage = false
    @State private var loadedImage: UIImage?
    @State private var isLoadingImage = false
    @State private var toastText: String?

    init(
        item: VaultItem,
        compactByDefault: Bool = true,
        onToggleRead: @escaping () -> Void,
        onEdit: @escaping () -> Void,
        onRetry: @escaping () -> Void,
        onDelete: @escaping () -> Void
    ) {
        self.item = item
        self.compactByDefault = compactByDefault
        self.onToggleRead = onToggleRead
        self.onEdit = onEdit
        self.onRetry = onRetry
        self.onDelete = onDelete
        self._isExpanded = State(initialValue: !compactByDefault || !item.isRead)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            // Top bar: Unread dot + Title + Time + Menu
            HStack(alignment: .top, spacing: 8) {
                if !item.isRead {
                    Circle()
                        .fill(VaultTheme.danger)
                        .frame(width: 8, height: 8)
                        .padding(.top, 6)
                }

                VStack(alignment: .leading, spacing: 3) {
                    Text(item.title)
                        .font(.system(size: 15, weight: item.isRead ? .medium : .semibold))
                        .foregroundStyle(.primary)
                        .lineLimit(isExpanded ? nil : 2)
                        .fixedSize(horizontal: false, vertical: true)

                    HStack(spacing: 6) {
                        Text(VaultDateFormat.shortDisplayTime(item.createdAt))
                            .font(.caption2)
                            .foregroundStyle(.tertiary)
                        if !item.appName.isEmpty {
                            Text("· \(item.appName)")
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                        }
                        if !item.sender.isEmpty && item.sender != item.appName {
                            Text("· \(item.sender)")
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        }
                    }
                }

                Spacer(minLength: 4)

                Menu {
                    Button {
                        onEdit()
                    } label: {
                        Label("编辑 / 修正分类", systemImage: "pencil")
                    }

                    Button {
                        onToggleRead()
                    } label: {
                        Label(item.isRead ? "标为未读" : "标为已读",
                              systemImage: item.isRead ? "envelope.badge" : "envelope.open")
                    }

                    Button {
                        UIPasteboard.general.string = item.rawContent.isEmpty ? item.summary : item.rawContent
                        triggerToast("已复制正文")
                    } label: {
                        Label("复制原文", systemImage: "doc.on.doc")
                    }

                    if item.isFailed || item.isProcessing {
                        Button {
                            onRetry()
                        } label: {
                            Label("重新 AI 提取", systemImage: "arrow.clockwise")
                        }
                    }

                    Divider()

                    Button(role: .destructive) {
                        showDeleteConfirm = true
                    } label: {
                        Label("删除记录", systemImage: "trash")
                    }
                } label: {
                    Image(systemName: "ellipsis")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .frame(width: 28, height: 24)
                }
            }
            .contentShape(Rectangle())
            .onTapGesture {
                withAnimation(.easeInOut(duration: 0.18)) {
                    isExpanded.toggle()
                }
                if !item.isRead {
                    onToggleRead()
                }
            }

            // Processing / Failed banner
            if item.isProcessing {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.mini)
                    Text("AI 正在后台提炼要点与待办...")
                        .font(.caption)
                        .foregroundStyle(VaultTheme.greenDark)
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .background(VaultTheme.green.opacity(0.10), in: RoundedRectangle(cornerRadius: 7))
            } else if item.isFailed {
                HStack(spacing: 8) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .foregroundStyle(.orange)
                        .font(.caption)
                    Text("提取失败：\(item.errorMessage.isEmpty ? "请稍后重试" : item.errorMessage)")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                    Spacer()
                    Button("重试", action: onRetry)
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(VaultTheme.green)
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .background(Color.orange.opacity(0.10), in: RoundedRectangle(cornerRadius: 7))
            }

            // Compact chips row (always concise)
            FlowChipsLayout(spacing: 5) {
                chipView(item.categoryLabel, bg: Color(uiColor: .tertiarySystemFill), fg: .secondary)
                importanceChip
                if !item.projectName.isEmpty {
                    chipView("项目: \(item.projectName)", bg: Color.purple.opacity(0.12), fg: .purple)
                }
                if item.hasImage {
                    chipView("含截图", bg: Color.teal.opacity(0.12), fg: .teal)
                }
                if item.isNoise {
                    chipView("噪音", bg: Color(uiColor: .systemGray5), fg: .secondary)
                }
                // Show pickup codes right on collapsed card for instant 1-tap copy!
                ForEach(item.entities.codes.prefix(2), id: \.self) { code in
                    Button {
                        UIPasteboard.general.string = code
                        triggerToast("已复制：\(code)")
                    } label: {
                        HStack(spacing: 3) {
                            Text(code)
                                .font(.system(.caption2, design: .monospaced).weight(.semibold))
                            Image(systemName: "doc.on.doc")
                                .font(.system(size: 9))
                        }
                        .padding(.horizontal, 7)
                        .padding(.vertical, 3)
                        .background(VaultTheme.green.opacity(0.15), in: RoundedRectangle(cornerRadius: 5))
                        .foregroundStyle(VaultTheme.greenDark)
                    }
                    .buttonStyle(.plain)
                }
            }

            // Summary (2 lines when collapsed, full when expanded)
            if !item.summary.isEmpty {
                Text(item.summary)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .lineLimit(isExpanded ? nil : 2)
                    .fixedSize(horizontal: false, vertical: true)
                    .onTapGesture {
                        withAnimation(.easeInOut(duration: 0.18)) { isExpanded.toggle() }
                        if !item.isRead { onToggleRead() }
                    }
            }

            if isExpanded {
                // Key points
                if !item.keyPoints.isEmpty {
                    VStack(alignment: .leading, spacing: 4) {
                        ForEach(item.keyPoints, id: \.self) { point in
                            HStack(alignment: .top, spacing: 6) {
                                Text("•").foregroundStyle(.secondary)
                                Text(point)
                                    .font(.footnote)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                        }
                    }
                    .padding(.top, 2)
                }

                // Interactive checkable Action Items + 1-tap Apple Reminders
                if !item.actionItems.isEmpty {
                    VStack(alignment: .leading, spacing: 6) {
                        ForEach(item.actionItems, id: \.self) { action in
                            let done = item.completedActions.contains(action)
                            HStack(alignment: .top, spacing: 8) {
                                Button {
                                    Task { await store.toggleAction(itemID: item.id, actionText: action) }
                                } label: {
                                    Image(systemName: done ? "checkmark.circle.fill" : "circle")
                                        .font(.subheadline)
                                        .foregroundStyle(done ? VaultTheme.green : .secondary)
                                }
                                .buttonStyle(.plain)

                                Text(action)
                                    .font(.footnote)
                                    .strikethrough(done, color: .secondary)
                                    .foregroundStyle(done ? .secondary : .primary)
                                    .fixedSize(horizontal: false, vertical: true)

                                Spacer(minLength: 4)

                                Button {
                                    Task {
                                        let res = await CalendarExporter.addReminder(
                                            title: action,
                                            notes: "来源：\(item.groupName) - \(item.title)"
                                        )
                                        switch res {
                                        case .success(let m): triggerToast(m)
                                        case .failure(let e): triggerToast(e.localizedDescription)
                                        }
                                    }
                                } label: {
                                    Image(systemName: "bell.badge.plus")
                                        .font(.caption)
                                        .foregroundStyle(VaultTheme.green)
                                }
                                .buttonStyle(.plain)
                            }
                        }
                    }
                    .padding(8)
                    .background(Color(uiColor: .tertiarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 8))
                }

                // Entities (dates with Calendar export, amounts, locations, codes, links)
                if !item.entities.isEmpty {
                    entitiesSection
                }

                // Attached screenshot preview
                if item.hasImage {
                    imagePreviewSection
                }

                Divider()

                // Footer actions
                HStack(spacing: 12) {
                    if let toastText {
                        Text(toastText)
                            .font(.caption2.weight(.medium))
                            .foregroundStyle(VaultTheme.green)
                    } else {
                        Text(item.isRead ? "已读" : "未读")
                            .font(.caption2)
                            .foregroundStyle(item.isRead ? .tertiary : VaultTheme.danger)
                    }

                    Spacer()

                    Button("编辑") { onEdit() }
                        .font(.caption.weight(.medium))
                        .foregroundStyle(.secondary)
                        .buttonStyle(.plain)

                    Button(showRaw ? "收起原文" : "原文") {
                        withAnimation(.easeInOut(duration: 0.16)) { showRaw.toggle() }
                    }
                    .font(.caption.weight(.medium))
                    .foregroundStyle(VaultTheme.linkBlue)
                    .buttonStyle(.plain)

                    Button("收起") {
                        withAnimation(.easeInOut(duration: 0.16)) { isExpanded = false }
                    }
                    .font(.caption)
                    .foregroundStyle(.tertiary)
                    .buttonStyle(.plain)
                }

                if showRaw {
                    Text(item.rawContent.isEmpty ? "（无原始文本）" : item.rawContent)
                        .font(.system(.caption, design: .monospaced))
                        .foregroundStyle(.primary)
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(10)
                        .background(Color(uiColor: .tertiarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 8))
                }
            } else if let toastText {
                Text(toastText)
                    .font(.caption2.weight(.medium))
                    .foregroundStyle(VaultTheme.green)
            }
        }
        .padding(12)
        .background(Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .stroke(!item.isRead ? VaultTheme.green.opacity(0.32) : Color.clear, lineWidth: 1)
        )
        .shadow(color: .black.opacity(0.03), radius: 2, y: 1)
        .confirmationDialog("确认从服务器删除这条记录？", isPresented: $showDeleteConfirm, titleVisibility: .visible) {
            Button("删除", role: .destructive) { onDelete() }
            Button("取消", role: .cancel) {}
        }
        .sheet(isPresented: $showFullImage) {
            if let img = loadedImage {
                NavigationStack {
                    ScrollView([.horizontal, .vertical]) {
                        Image(uiImage: img)
                            .resizable()
                            .scaledToFit()
                            .padding()
                    }
                    .background(Color.black.ignoresSafeArea())
                    .navigationTitle("原始截图")
                    .navigationBarTitleDisplayMode(.inline)
                    .toolbar {
                        ToolbarItem(placement: .confirmationAction) {
                            Button("关闭") { showFullImage = false }
                        }
                    }
                }
            }
        }
    }

    // MARK: - Subviews

    @ViewBuilder
    private var imagePreviewSection: some View {
        Group {
            if let img = loadedImage {
                Image(uiImage: img)
                    .resizable()
                    .scaledToFit()
                    .frame(maxHeight: 200)
                    .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                    .onTapGesture { showFullImage = true }
            } else if isLoadingImage {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text("正在加载原始截图...").font(.caption).foregroundStyle(.secondary)
                }
                .padding(.vertical, 6)
            } else {
                Button {
                    Task { await fetchImage() }
                } label: {
                    Label("查看原始截图", systemImage: "photo")
                        .font(.caption.weight(.medium))
                        .foregroundStyle(VaultTheme.green)
                }
                .buttonStyle(.plain)
            }
        }
        .task {
            if loadedImage == nil && !isLoadingImage {
                await fetchImage()
            }
        }
    }

    private func fetchImage() async {
        isLoadingImage = true
        defer { isLoadingImage = false }
        if let data = await store.loadImageData(forItemID: item.id), let img = UIImage(data: data) {
            loadedImage = img
        }
    }

    @ViewBuilder
    private var importanceChip: some View {
        switch item.importance {
        case "high":
            chipView("高优先", bg: Color.red.opacity(0.12), fg: .red)
        case "medium":
            chipView("中", bg: Color.orange.opacity(0.14), fg: .orange)
        default:
            chipView("低", bg: Color(uiColor: .tertiarySystemFill), fg: .secondary)
        }
    }

    private func chipView(_ text: String, bg: Color, fg: Color) -> some View {
        Text(text)
            .font(.caption2.weight(.medium))
            .padding(.horizontal, 7)
            .padding(.vertical, 3)
            .background(bg, in: RoundedRectangle(cornerRadius: 5, style: .continuous))
            .foregroundStyle(fg)
    }

    private var entitiesSection: some View {
        VStack(alignment: .leading, spacing: 5) {
            if !item.entities.dates.isEmpty {
                let joined = item.entities.dates.joined(separator: "、")
                HStack(spacing: 6) {
                    Text("时间：\(joined)")
                        .font(.caption)
                    Spacer(minLength: 4)
                    Button {
                        Task {
                            let res = await CalendarExporter.addCalendarEvent(
                                title: item.title,
                                dateHint: item.entities.dates.first,
                                location: item.entities.locations.first,
                                notes: item.summary
                            )
                            switch res {
                            case .success(let m): triggerToast(m)
                            case .failure(let e): triggerToast(e.localizedDescription)
                            }
                        }
                    } label: {
                        Label("加日历", systemImage: "calendar.badge.plus")
                            .font(.caption2.weight(.medium))
                            .foregroundStyle(.blue)
                    }
                    .buttonStyle(.plain)
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 4)
                .background(Color(uiColor: .tertiarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 6))
            }

            entityRow("金额", values: item.entities.amounts, copyable: true)
            entityRow("人物/机构", values: item.entities.people, copyable: false)
            entityRow("地点", values: item.entities.locations, copyable: true)
            entityRow("单号/编码", values: item.entities.codes, copyable: true)

            if !item.entities.links.isEmpty {
                VStack(alignment: .leading, spacing: 3) {
                    ForEach(item.entities.links, id: \.self) { rawLink in
                        if let url = URL(string: rawLink) {
                            Link(destination: url) {
                                HStack(spacing: 4) {
                                    Image(systemName: "link").font(.caption2)
                                    Text(rawLink).font(.caption).lineLimit(1).truncationMode(.middle)
                                }
                                .foregroundStyle(VaultTheme.linkBlue)
                            }
                        }
                    }
                }
            }
        }
    }

    @ViewBuilder
    private func entityRow(_ label: String, values: [String], copyable: Bool) -> some View {
        if !values.isEmpty {
            let joined = values.joined(separator: "、")
            HStack(alignment: .firstTextBaseline, spacing: 4) {
                Text("\(label)：")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                Text(joined)
                    .font(.caption)
                    .foregroundStyle(.primary)
                if copyable {
                    Button {
                        UIPasteboard.general.string = values.count == 1 ? values[0] : joined
                        triggerToast("已复制\(label)")
                    } label: {
                        Image(systemName: "doc.on.doc")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
            .background(Color(uiColor: .tertiarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 6))
        }
    }

    private func triggerToast(_ message: String) {
        withAnimation { toastText = message }
        Task {
            try? await Task.sleep(for: .seconds(1.6))
            withAnimation { toastText = nil }
        }
    }
}

/// Compact wrapping flow layout for metadata chips.
struct FlowChipsLayout: Layout {
    var spacing: CGFloat = 6

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let maxWidth = proposal.width ?? .infinity
        var currentX: CGFloat = 0
        var currentY: CGFloat = 0
        var lineHeight: CGFloat = 0

        for subview in subviews {
            let size = subview.sizeThatFits(.unspecified)
            if currentX + size.width > maxWidth, currentX > 0 {
                currentX = 0
                currentY += lineHeight + spacing
                lineHeight = 0
            }
            currentX += size.width + spacing
            lineHeight = max(lineHeight, size.height)
        }
        return CGSize(width: maxWidth.isFinite ? maxWidth : currentX, height: currentY + lineHeight)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var currentX = bounds.minX
        var currentY = bounds.minY
        var lineHeight: CGFloat = 0

        for subview in subviews {
            let size = subview.sizeThatFits(.unspecified)
            if currentX + size.width > bounds.maxX, currentX > bounds.minX {
                currentX = bounds.minX
                currentY += lineHeight + spacing
                lineHeight = 0
            }
            subview.place(at: CGPoint(x: currentX, y: currentY), proposal: ProposedViewSize(size))
            currentX += size.width + spacing
            lineHeight = max(lineHeight, size.height)
        }
    }
}
