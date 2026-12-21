import PhotosUI
import SwiftUI
import UIKit

struct ManualIngestView: View {
    @EnvironmentObject private var store: VaultStore

    @State private var source = "note"
    @State private var appName = ""
    @State private var sender = ""
    @State private var content = ""
    @State private var showMoreMeta = false

    @State private var selectedPhotoItem: PhotosPickerItem?
    @State private var selectedImageData: Data?
    @State private var selectedPreviewImage: UIImage?

    @State private var isSubmitting = false
    @State private var statusMessage: String?
    @State private var statusIsError = false

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    ZStack(alignment: .topLeading) {
                        if content.isEmpty {
                            Text("输入或粘贴文本、短信、取件码、备忘，AI 会自动归类并提炼待办...")
                                .foregroundStyle(.tertiary)
                                .padding(.top, 8)
                                .padding(.leading, 4)
                        }
                        TextEditor(text: $content)
                            .frame(minHeight: 130)
                    }
                } header: {
                    HStack {
                        Text("快速记录")
                        Spacer()
                        Button {
                            pasteFromClipboard()
                        } label: {
                            Label("粘贴剪贴板(文/图)", systemImage: "doc.on.clipboard")
                                .font(.caption)
                                .textCase(nil)
                        }
                    }
                }

                Section("截图 / 图片识别（多模态）") {
                    PhotosPicker(selection: $selectedPhotoItem, matching: .images) {
                        Label(
                            selectedPreviewImage == nil ? "从相册选择截图或图片" : "更换已选图片",
                            systemImage: "photo.on.rectangle.angled"
                        )
                        .foregroundStyle(VaultTheme.green)
                    }
                    .onChange(of: selectedPhotoItem) { _, newItem in
                        Task { await loadPickedPhoto(newItem) }
                    }

                    if let uiImage = selectedPreviewImage {
                        VStack(alignment: .leading, spacing: 8) {
                            Image(uiImage: uiImage)
                                .resizable()
                                .scaledToFit()
                                .frame(maxHeight: 220)
                                .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))

                            HStack {
                                if let bytes = selectedImageData?.count {
                                    Text("图片大小：\(ByteCountFormatter.string(fromByteCount: Int64(bytes), countStyle: .file))")
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }
                                Spacer()
                                Button("移除图片", role: .destructive) {
                                    selectedPhotoItem = nil
                                    selectedImageData = nil
                                    selectedPreviewImage = nil
                                }
                                .font(.caption)
                            }
                        }
                        .padding(.vertical, 4)
                    }
                }

                Section {
                    DisclosureGroup("补充来源信息（可选，AI 会自动识别）", isExpanded: $showMoreMeta) {
                        Picker("来源渠道", selection: $source) {
                            ForEach(VaultCatalog.ingestSources, id: \.code) { item in
                                Text(item.label).tag(item.code)
                            }
                        }
                        TextField("项目 / 来源软件（如 微信 / 招商银行）", text: $appName)
                        TextField("发件人（如 菜鸟驿站 / 张经理）", text: $sender)
                    }
                    .font(.subheadline)
                }

                Section {
                    Button {
                        Task { await submit() }
                    } label: {
                        HStack(spacing: 8) {
                            if isSubmitting {
                                ProgressView()
                                    .tint(.white)
                            }
                            Text(isSubmitting ? "正在秒速提交..." : "立即归档（后台 AI 提炼）")
                                .font(.headline)
                        }
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 6)
                    }
                    .listRowBackground(VaultTheme.green)
                    .foregroundStyle(.white)
                    .disabled(isSubmitting || (content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && selectedImageData == nil))
                }

                if let statusMessage {
                    Section("状态") {
                        Label(statusMessage, systemImage: statusIsError ? "exclamationmark.triangle.fill" : "checkmark.circle.fill")
                            .foregroundStyle(statusIsError ? .orange : VaultTheme.green)
                            .font(.subheadline)
                    }
                }
            }
            .navigationTitle("快速录入")
            .navigationBarTitleDisplayMode(.inline)
            .scrollDismissesKeyboard(.interactively)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    if !content.isEmpty || selectedImageData != nil || !appName.isEmpty || !sender.isEmpty {
                        Button("清空") { resetForm() }
                    }
                }
            }
        }
    }

    private func pasteFromClipboard() {
        let pb = UIPasteboard.general
        if let img = pb.image {
            selectedPreviewImage = img
            selectedImageData = compressImageForUpload(img)
            source = "screenshot"
            statusIsError = false
            statusMessage = "已从剪贴板粘贴截图"
            return
        }
        if let clip = pb.string, !clip.isEmpty {
            content = clip
            source = "clipboard"
            statusIsError = false
            statusMessage = "已粘贴剪贴板文本"
        }
    }

    private func loadPickedPhoto(_ pickerItem: PhotosPickerItem?) async {
        guard let pickerItem else { return }
        guard let rawData = try? await pickerItem.loadTransferable(type: Data.self),
              let image = UIImage(data: rawData) else {
            statusIsError = true
            statusMessage = "读取所选图片失败"
            return
        }
        selectedPreviewImage = image
        selectedImageData = compressImageForUpload(image)
        if content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            source = "screenshot"
        }
    }

    private func compressImageForUpload(_ image: UIImage) -> Data? {
        let maxDimension: CGFloat = 2048
        let size = image.size
        let targetImage: UIImage
        if max(size.width, size.height) > maxDimension {
            let scale = maxDimension / max(size.width, size.height)
            let newSize = CGSize(width: size.width * scale, height: size.height * scale)
            let renderer = UIGraphicsImageRenderer(size: newSize)
            targetImage = renderer.image { _ in
                image.draw(in: CGRect(origin: .zero, size: newSize))
            }
        } else {
            targetImage = image
        }
        return targetImage.jpegData(compressionQuality: 0.82)
    }

    private func submit() async {
        isSubmitting = true
        statusMessage = nil
        statusIsError = false
        defer { isSubmitting = false }

        do {
            let res = try await store.submitIngest(
                source: source,
                appName: appName.trimmingCharacters(in: .whitespacesAndNewlines),
                sender: sender.trimmingCharacters(in: .whitespacesAndNewlines),
                content: content.trimmingCharacters(in: .whitespacesAndNewlines),
                imageData: selectedImageData
            )
            statusIsError = false
            if res.status == "duplicate" {
                statusMessage = "已存在相同记录（自动去重）"
            } else if res.status == "queued" {
                statusMessage = "已秒速入库，AI 正在后台提炼要点与待办"
            } else {
                statusMessage = "提取完成并已归档：\(res.item.title)"
            }
            content = ""
            selectedPhotoItem = nil
            selectedImageData = nil
            selectedPreviewImage = nil
        } catch {
            statusIsError = true
            statusMessage = error.localizedDescription
        }
    }

    private func resetForm() {
        appName = ""
        sender = ""
        content = ""
        selectedPhotoItem = nil
        selectedImageData = nil
        selectedPreviewImage = nil
        statusMessage = nil
    }
}
