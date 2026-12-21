import SwiftUI

struct EditItemSheet: View {
    @EnvironmentObject private var store: VaultStore
    @Environment(\.dismiss) private var dismiss

    let item: VaultItem

    @State private var title: String
    @State private var summary: String
    @State private var appName: String
    @State private var projectName: String
    @State private var sender: String
    @State private var category: String
    @State private var importance: String
    @State private var isNoise: Bool
    @State private var actionText: String

    @State private var isSaving = false
    @State private var errorMessage: String?

    init(item: VaultItem) {
        self.item = item
        self._title = State(initialValue: item.title)
        self._summary = State(initialValue: item.summary)
        self._appName = State(initialValue: item.appName)
        self._projectName = State(initialValue: item.projectName)
        self._sender = State(initialValue: item.sender)
        self._category = State(initialValue: item.category)
        self._importance = State(initialValue: item.importance)
        self._isNoise = State(initialValue: item.isNoise)
        self._actionText = State(initialValue: item.actionItems.joined(separator: "\n"))
    }

    var body: some View {
        NavigationStack {
            Form {
                Section("核心内容") {
                    TextField("标题", text: $title)
                    TextEditor(text: $summary)
                        .frame(minHeight: 80)
                }

                Section("归类与分组（修正 AI 识别）") {
                    TextField("来源软件（如 微信 / 招商银行）", text: $appName)
                    TextField("开发项目名（仅开发工具填写）", text: $projectName)
                    TextField("发件人", text: $sender)

                    Picker("内容分类", selection: $category) {
                        ForEach(VaultCatalog.editableCategories, id: \.code) { c in
                            Text(c.label).tag(c.code)
                        }
                    }

                    Picker("重要度", selection: $importance) {
                        Text("高优先").tag("high")
                        Text("中").tag("medium")
                        Text("低").tag("low")
                    }
                    .pickerStyle(.segmented)

                    Toggle("标记为验证码 / 广告噪音", isOn: $isNoise)
                        .tint(VaultTheme.green)
                }

                Section {
                    TextEditor(text: $actionText)
                        .frame(minHeight: 72)
                } header: {
                    Text("待办事项（每行一条）")
                }

                if let errorMessage {
                    Section {
                        Text(errorMessage)
                            .font(.footnote)
                            .foregroundStyle(VaultTheme.danger)
                    }
                }
            }
            .navigationTitle("编辑记录")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(isSaving ? "保存中..." : "保存") {
                        Task { await save() }
                    }
                    .disabled(isSaving || title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    .fontWeight(.semibold)
                }
            }
        }
    }

    private func save() async {
        isSaving = true
        errorMessage = nil
        defer { isSaving = false }

        let parsedActions = actionText
            .components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }

        let payload = UpdateItemPayload(
            title: title.trimmingCharacters(in: .whitespacesAndNewlines),
            summary: summary.trimmingCharacters(in: .whitespacesAndNewlines),
            appName: appName.trimmingCharacters(in: .whitespacesAndNewlines),
            projectName: projectName.trimmingCharacters(in: .whitespacesAndNewlines),
            sender: sender.trimmingCharacters(in: .whitespacesAndNewlines),
            category: category,
            importance: importance,
            isNoise: isNoise,
            actionItems: parsedActions
        )
        do {
            _ = try await store.updateItem(id: item.id, payload: payload)
            dismiss()
        } catch {
            errorMessage = error.localizedDescription
        }
    }
}
