import SwiftUI

/// Lightweight native Markdown block renderer shared across Daily Digest and AI Chat replies.
public struct MarkdownBlocksView: View {
    public let markdown: String
    public let baseFont: Font
    public let textColor: Color

    public init(markdown: String, baseFont: Font = .subheadline, textColor: Color = .primary) {
        self.markdown = markdown
        self.baseFont = baseFont
        self.textColor = textColor
    }

    private var lines: [String] {
        markdown.components(separatedBy: .newlines)
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            ForEach(Array(lines.enumerated()), id: \.offset) { _, line in
                renderLine(line)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .textSelection(.enabled)
    }

    @ViewBuilder
    private func renderLine(_ raw: String) -> some View {
        let trimmed = raw.trimmingCharacters(in: .whitespaces)
        if trimmed.isEmpty {
            Spacer().frame(height: 2)
        } else if trimmed == "---" || trimmed == "***" {
            Divider().padding(.vertical, 4)
        } else if trimmed.hasPrefix("# ") {
            inlineMarkdown(String(trimmed.dropFirst(2)))
                .font(.title3.weight(.bold))
                .foregroundStyle(textColor)
                .padding(.bottom, 3)
        } else if trimmed.hasPrefix("## ") {
            inlineMarkdown(String(trimmed.dropFirst(3)))
                .font(.headline)
                .foregroundStyle(textColor)
                .padding(.top, 6)
        } else if trimmed.hasPrefix("### ") {
            inlineMarkdown(String(trimmed.dropFirst(4)))
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(VaultTheme.greenDark)
                .padding(.top, 6)
        } else if trimmed.hasPrefix("> ") {
            HStack(spacing: 8) {
                RoundedRectangle(cornerRadius: 2)
                    .fill(VaultTheme.green.opacity(0.6))
                    .frame(width: 3)
                inlineMarkdown(String(trimmed.dropFirst(2)))
                    .font(baseFont)
                    .foregroundStyle(.secondary)
            }
            .padding(.vertical, 2)
        } else if trimmed.hasPrefix("- [x] ") || trimmed.hasPrefix("- [X] ") {
            HStack(alignment: .top, spacing: 6) {
                Image(systemName: "checkmark.square.fill")
                    .font(.caption)
                    .foregroundStyle(VaultTheme.green)
                    .padding(.top, 3)
                inlineMarkdown(String(trimmed.dropFirst(6)))
                    .font(baseFont)
                    .strikethrough(true, color: .secondary)
                    .foregroundStyle(.secondary)
            }
            .padding(.leading, raw.hasPrefix("  ") ? 14 : 0)
        } else if trimmed.hasPrefix("- [ ] ") {
            HStack(alignment: .top, spacing: 6) {
                Image(systemName: "square")
                    .font(.caption)
                    .foregroundStyle(VaultTheme.green)
                    .padding(.top, 3)
                inlineMarkdown(String(trimmed.dropFirst(6)))
                    .font(baseFont)
                    .foregroundStyle(textColor)
            }
            .padding(.leading, raw.hasPrefix("  ") ? 14 : 0)
        } else if trimmed.hasPrefix("- ") || trimmed.hasPrefix("* ") {
            HStack(alignment: .top, spacing: 6) {
                Text("•")
                    .foregroundStyle(.secondary)
                inlineMarkdown(String(trimmed.dropFirst(2)))
                    .font(baseFont)
                    .foregroundStyle(textColor)
            }
            .padding(.leading, raw.hasPrefix("  ") ? 14 : 0)
        } else if let dotRange = trimmed.range(of: #"^\d+\.\s+"#, options: .regularExpression) {
            let prefix = String(trimmed[..<dotRange.upperBound]).trimmingCharacters(in: .whitespaces)
            let rest = String(trimmed[dotRange.upperBound...])
            HStack(alignment: .top, spacing: 6) {
                Text(prefix)
                    .font(baseFont.weight(.semibold))
                    .foregroundStyle(VaultTheme.greenDark)
                inlineMarkdown(rest)
                    .font(baseFont)
                    .foregroundStyle(textColor)
            }
        } else if trimmed.hasPrefix("```") {
            EmptyView()
        } else {
            inlineMarkdown(trimmed)
                .font(baseFont)
                .foregroundStyle(textColor)
        }
    }

    private func inlineMarkdown(_ text: String) -> Text {
        if let attr = try? AttributedString(
            markdown: text,
            options: AttributedString.MarkdownParsingOptions(interpretedSyntax: .inlineOnlyPreservingWhitespace)
        ) {
            return Text(attr)
        }
        return Text(text)
    }
}
