import SwiftUI
import UIKit

struct DigestView: View {
    @EnvironmentObject private var store: VaultStore
    @State private var showRawMarkdown = false
    @State private var copiedBanner = false

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                HStack(spacing: 12) {
                    DatePicker(
                        "汇总日期",
                        selection: $store.digestDate,
                        in: ...Date(),
                        displayedComponents: .date
                    )
                    .labelsHidden()
                    .onChange(of: store.digestDate) { _, _ in
                        Task { await store.loadDigest() }
                    }

                    Spacer()

                    Picker("显示模式", selection: $showRawMarkdown) {
                        Text("阅读").tag(false)
                        Text("源码").tag(true)
                    }
                    .pickerStyle(.segmented)
                    .frame(width: 120)
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 10)
                .background(Color(uiColor: .secondarySystemGroupedBackground))

                Divider()

                ScrollView {
                    if store.isLoadingDigest {
                        ProgressView("正在加载每日汇总...")
                            .padding(.top, 48)
                    } else if store.digestMarkdown.isEmpty {
                        ContentUnavailableView(
                            "暂无汇总内容",
                            systemImage: "doc.text",
                            description: Text("选择日期后会自动拉取当天的 Markdown 汇总。")
                        )
                        .padding(.top, 40)
                    } else {
                        VStack(alignment: .leading, spacing: 12) {
                            if showRawMarkdown {
                                Text(store.digestMarkdown)
                                    .font(.system(.footnote, design: .monospaced))
                                    .textSelection(.enabled)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                            } else {
                                MarkdownBlocksView(markdown: store.digestMarkdown)
                            }
                        }
                        .padding(16)
                        .background(Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                        .padding(14)
                    }
                }
                .background(Color(uiColor: .systemGroupedBackground))
                .refreshable {
                    await store.loadDigest()
                }
            }
            .navigationTitle("每日汇总")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItemGroup(placement: .topBarTrailing) {
                    Button {
                        UIPasteboard.general.string = store.digestMarkdown
                        withAnimation { copiedBanner = true }
                        Task {
                            try? await Task.sleep(for: .seconds(1.5))
                            withAnimation { copiedBanner = false }
                        }
                    } label: {
                        Image(systemName: copiedBanner ? "checkmark" : "doc.on.doc")
                    }
                    .disabled(store.digestMarkdown.isEmpty)

                    if !store.digestMarkdown.isEmpty {
                        ShareLink(item: store.digestMarkdown) {
                            Image(systemName: "square.and.arrow.up")
                        }
                    }
                }
            }
            .task {
                if store.digestMarkdown.isEmpty {
                    await store.loadDigest()
                }
            }
        }
    }
}
