import SwiftUI

struct FilterSheetView: View {
    @Environment(\.dismiss) private var dismiss
    @State private var draft: VaultFilter
    @State private var useCustomDate: Bool
    @State private var customFrom: Date
    @State private var customTo: Date

    let onApply: (VaultFilter) -> Void

    init(filter: VaultFilter, onApply: @escaping (VaultFilter) -> Void) {
        self._draft = State(initialValue: filter)
        let isCustom = filter.timePreset == nil && (!filter.dateFrom.isEmpty || !filter.dateTo.isEmpty)
        self._useCustomDate = State(initialValue: isCustom)
        self._customFrom = State(initialValue: VaultDateFormat.date(fromDayString: filter.dateFrom) ?? Date())
        self._customTo = State(initialValue: VaultDateFormat.date(fromDayString: filter.dateTo) ?? Date())
        self.onApply = onApply
    }

    var body: some View {
        NavigationStack {
            Form {
                Section("时间范围") {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 8) {
                            ForEach(TimePreset.allCases) { preset in
                                filterPill(
                                    title: preset.label,
                                    selected: !useCustomDate && draft.timePreset == preset
                                ) {
                                    useCustomDate = false
                                    draft.applyTimePreset(preset)
                                }
                            }
                        }
                        .padding(.vertical, 2)
                    }

                    Toggle("自定义日期区间", isOn: $useCustomDate)
                        .tint(VaultTheme.green)
                        .onChange(of: useCustomDate) { _, enabled in
                            if enabled {
                                draft.timePreset = nil
                                draft.dateFrom = VaultDateFormat.dayString(from: customFrom)
                                draft.dateTo = VaultDateFormat.dayString(from: customTo)
                            } else {
                                draft.applyTimePreset(.all)
                            }
                        }

                    if useCustomDate {
                        DatePicker("开始日期", selection: $customFrom, displayedComponents: .date)
                            .onChange(of: customFrom) { _, newVal in
                                draft.dateFrom = VaultDateFormat.dayString(from: newVal)
                            }
                        DatePicker("结束日期", selection: $customTo, displayedComponents: .date)
                            .onChange(of: customTo) { _, newVal in
                                draft.dateTo = VaultDateFormat.dayString(from: newVal)
                            }
                    }
                }

                Section("阅读状态") {
                    Picker("阅读状态", selection: $draft.readStatus) {
                        ForEach(ReadStatusFilter.allCases) { st in
                            Text(st.label).tag(st)
                        }
                    }
                    .pickerStyle(.segmented)
                }

                Section("内容分类") {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 68), spacing: 8)], spacing: 8) {
                        ForEach(VaultCatalog.categories, id: \.code) { cat in
                            filterPill(title: cat.label, selected: draft.category == cat.code) {
                                draft.category = cat.code
                            }
                        }
                    }
                    .padding(.vertical, 4)
                }

                Section("来源与重要度") {
                    Picker("来源渠道", selection: $draft.source) {
                        ForEach(VaultCatalog.sources, id: \.code) { src in
                            Text(src.label).tag(src.code)
                        }
                    }

                    Picker("重要度", selection: $draft.importance) {
                        ForEach(VaultCatalog.importances, id: \.code) { imp in
                            Text(imp.label).tag(imp.code)
                        }
                    }

                    Toggle("包含验证码 / 广告噪音", isOn: $draft.includeNoise)
                        .tint(VaultTheme.green)
                }

                Section {
                    Button("重置所有筛选", role: .destructive) {
                        let q = draft.query
                        draft.reset()
                        draft.query = q
                        useCustomDate = false
                    }
                }
            }
            .navigationTitle("筛选记录")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("应用") {
                        onApply(draft)
                        dismiss()
                    }
                    .fontWeight(.semibold)
                }
            }
        }
    }

    private func filterPill(title: String, selected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.subheadline.weight(selected ? .semibold : .regular))
                .frame(maxWidth: .infinity)
                .padding(.horizontal, 12)
                .padding(.vertical, 7)
                .background(selected ? VaultTheme.green.opacity(0.16) : Color(uiColor: .tertiarySystemFill))
                .foregroundStyle(selected ? VaultTheme.greenDark : .primary)
                .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .stroke(selected ? VaultTheme.green : .clear, lineWidth: 1)
                )
        }
        .buttonStyle(.plain)
    }
}
