import SwiftUI
import UIKit

enum MarkdownBlock: Identifiable {
    case heading(id: Int, level: Int, text: String)
    case code(id: Int, language: String, content: String)
    case table(id: Int, headers: [String], rows: [[String]])
    case quote(id: Int, text: String)
    case listItem(id: Int, bullet: String, text: String)
    case divider(id: Int)
    case paragraph(id: Int, text: String)

    var id: Int {
        switch self {
        case .heading(let id, _, _),
             .code(let id, _, _),
             .table(let id, _, _),
             .quote(let id, _),
             .listItem(let id, _, _),
             .divider(let id),
             .paragraph(let id, _):
            return id
        }
    }
}

private final class CachedMarkdownBlocks: NSObject {
    let blocks: [MarkdownBlock]
    init(_ blocks: [MarkdownBlock]) {
        self.blocks = blocks
    }
}

private final class MarkdownParseCache {
    static let shared = MarkdownParseCache()

    private let cache: NSCache<NSString, CachedMarkdownBlocks> = {
        let c = NSCache<NSString, CachedMarkdownBlocks>()
        c.countLimit = 256
        return c
    }()

    func blocks(for text: String, useCache: Bool) -> [MarkdownBlock] {
        if useCache, let hit = cache.object(forKey: text as NSString) {
            return hit.blocks
        }
        let parsed = Self.parseBlocks(text)
        if useCache && text.count <= 40_000 {
            cache.setObject(CachedMarkdownBlocks(parsed), forKey: text as NSString)
        }
        return parsed
    }

    private static func splitTableRow(_ line: String) -> [String] {
        var trimmed = line.trimmingCharacters(in: .whitespaces)
        if trimmed.hasPrefix("|") { trimmed.removeFirst() }
        if trimmed.hasSuffix("|") { trimmed.removeLast() }
        return trimmed.components(separatedBy: "|").map { $0.trimmingCharacters(in: .whitespaces) }
    }

    private static func isTableSeparatorLine(_ line: String) -> Bool {
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        guard trimmed.contains("-") && trimmed.contains("|") else { return false }
        let cells = splitTableRow(trimmed)
        guard !cells.isEmpty else { return false }
        return cells.allSatisfy { cell in
            let stripped = cell.replacingOccurrences(of: ":", with: "")
            return stripped.count >= 2 && stripped.allSatisfy({ $0 == "-" })
        }
    }

    private static func parseBlocks(_ raw: String) -> [MarkdownBlock] {
        let lines = raw.replacingOccurrences(of: "\r\n", with: "\n").components(separatedBy: "\n")
        var blocks: [MarkdownBlock] = []
        var nextID = 0
        var idx = 0
        var paragraphBuffer: [String] = []

        func flushParagraph() {
            guard !paragraphBuffer.isEmpty else { return }
            let joined = paragraphBuffer.joined(separator: "\n")
            blocks.append(.paragraph(id: nextID, text: joined))
            nextID += 1
            paragraphBuffer.removeAll()
        }

        while idx < lines.count {
            let line = lines[idx]
            let trimmed = line.trimmingCharacters(in: .whitespaces)

            // Fenced code block
            if trimmed.hasPrefix("```") {
                flushParagraph()
                let lang = String(trimmed.dropFirst(3)).trimmingCharacters(in: .whitespaces)
                var codeLines: [String] = []
                idx += 1
                while idx < lines.count {
                    if lines[idx].trimmingCharacters(in: .whitespaces).hasPrefix("```") {
                        idx += 1
                        break
                    }
                    codeLines.append(lines[idx])
                    idx += 1
                }
                blocks.append(.code(id: nextID, language: lang, content: codeLines.joined(separator: "\n")))
                nextID += 1
                continue
            }

            // GFM Pipe Table (Header + Separator + 0..N body rows)
            if trimmed.contains("|"),
               idx + 1 < lines.count,
               isTableSeparatorLine(lines[idx + 1]) {
                let headers = splitTableRow(trimmed)
                if headers.count >= 2 {
                    flushParagraph()
                    idx += 2
                    var rows: [[String]] = []
                    while idx < lines.count {
                        let rowTrimmed = lines[idx].trimmingCharacters(in: .whitespaces)
                        if rowTrimmed.isEmpty || !rowTrimmed.contains("|") { break }
                        var cols = splitTableRow(rowTrimmed)
                        if cols.count < headers.count {
                            cols.append(contentsOf: Array(repeating: "", count: headers.count - cols.count))
                        } else if cols.count > headers.count {
                            cols = Array(cols.prefix(headers.count))
                        }
                        rows.append(cols)
                        idx += 1
                    }
                    blocks.append(.table(id: nextID, headers: headers, rows: rows))
                    nextID += 1
                    continue
                }
            }

            if trimmed.isEmpty {
                flushParagraph()
                idx += 1
                continue
            }

            // Divider
            if trimmed == "---" || trimmed == "***" || trimmed == "___" {
                flushParagraph()
                blocks.append(.divider(id: nextID))
                nextID += 1
                idx += 1
                continue
            }

            // Heading
            if trimmed.hasPrefix("### ") {
                flushParagraph()
                blocks.append(.heading(id: nextID, level: 3, text: String(trimmed.dropFirst(4))))
                nextID += 1
                idx += 1
                continue
            } else if trimmed.hasPrefix("## ") {
                flushParagraph()
                blocks.append(.heading(id: nextID, level: 2, text: String(trimmed.dropFirst(3))))
                nextID += 1
                idx += 1
                continue
            } else if trimmed.hasPrefix("# ") {
                flushParagraph()
                blocks.append(.heading(id: nextID, level: 1, text: String(trimmed.dropFirst(2))))
                nextID += 1
                idx += 1
                continue
            }

            // Blockquote
            if trimmed.hasPrefix("> ") {
                flushParagraph()
                blocks.append(.quote(id: nextID, text: String(trimmed.dropFirst(2))))
                nextID += 1
                idx += 1
                continue
            }

            // Unordered list
            if trimmed.hasPrefix("- ") || trimmed.hasPrefix("* ") || trimmed.hasPrefix("• ") {
                flushParagraph()
                blocks.append(.listItem(id: nextID, bullet: "•", text: String(trimmed.dropFirst(2))))
                nextID += 1
                idx += 1
                continue
            }

            // Ordered list (e.g. "1. item")
            if let dotRange = trimmed.range(of: ". "),
               dotRange.lowerBound > trimmed.startIndex,
               trimmed[..<dotRange.lowerBound].allSatisfy({ $0.isNumber }) {
                flushParagraph()
                let num = String(trimmed[..<dotRange.lowerBound]) + "."
                let rest = String(trimmed[dotRange.upperBound...])
                blocks.append(.listItem(id: nextID, bullet: num, text: rest))
                nextID += 1
                idx += 1
                continue
            }

            paragraphBuffer.append(line)
            idx += 1
        }

        flushParagraph()
        return blocks
    }
}

struct HTMLPreviewPayload: Identifiable {
    let id = UUID()
    let title: String
    let html: String
}

/// Editorial Kettu-style iOS 15 SwiftUI Markdown renderer with NSCache-backed block parsing,
/// native GFM tables, neutral sunken code blocks, 1-tap copy, and live HTML Artifact preview.
struct MarkdownRendererView: View {
    let text: String
    var isStreaming: Bool = false

    @State private var copiedBlockID: Int?
    @State private var htmlPreview: HTMLPreviewPayload?

    var body: some View {
        let blocks = MarkdownParseCache.shared.blocks(for: text, useCache: !isStreaming)

        VStack(alignment: .leading, spacing: 9) {
            ForEach(blocks) { block in
                switch block {
                case .heading(_, let level, let content):
                    inlineMarkdownText(content)
                        .font(headingFont(level))
                        .foregroundColor(PGTheme.primaryText)
                        .padding(.top, level == 1 ? 8 : 4)

                case .code(let id, let lang, let code):
                    codeBlockView(id: id, language: lang, code: code)

                case .table(_, let headers, let rows):
                    tableBlockView(headers: headers, rows: rows)

                case .quote(_, let content):
                    HStack(alignment: .top, spacing: 10) {
                        Rectangle()
                            .fill(PGTheme.strongBorder)
                            .frame(width: 2)
                        inlineMarkdownText(content)
                            .font(.system(size: 14.5))
                            .foregroundColor(PGTheme.secondaryText)
                            .lineSpacing(3)
                    }
                    .padding(.vertical, 2)

                case .listItem(_, let bullet, let content):
                    HStack(alignment: .top, spacing: 7) {
                        Text(bullet)
                            .font(.system(size: 14.5, weight: .medium))
                            .foregroundColor(PGTheme.tertiaryText)
                            .frame(minWidth: 16, alignment: .trailing)
                        inlineMarkdownText(content)
                            .font(.system(size: 15.5))
                            .foregroundColor(PGTheme.proseText)
                            .lineSpacing(3.5)
                            .fixedSize(horizontal: false, vertical: true)
                    }

                case .divider:
                    Rectangle()
                        .fill(PGTheme.subtleBorder)
                        .frame(height: 0.7)
                        .padding(.vertical, 6)

                case .paragraph(_, let content):
                    inlineMarkdownText(content)
                        .font(.system(size: 15.5))
                        .foregroundColor(PGTheme.proseText)
                        .lineSpacing(3.5)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .textSelection(.enabled)
        .sheet(item: $htmlPreview) { payload in
            NavigationView {
                HTMLWebView(htmlContent: payload.html)
                    .navigationTitle(payload.title)
                    .navigationBarTitleDisplayMode(.inline)
                    .toolbar {
                        ToolbarItem(placement: .navigationBarTrailing) {
                            Button("完成") { htmlPreview = nil }
                        }
                    }
            }
            .navigationViewStyle(.stack)
        }
    }

    // MARK: - Native iOS 15 Horizontally-Scrollable GFM Table

    private func tableBlockView(headers: [String], rows: [[String]]) -> some View {
        let colWidths: [CGFloat] = headers.indices.map { colIdx in
            var maxLen = headers[colIdx].count
            for row in rows where colIdx < row.count {
                maxLen = max(maxLen, row[colIdx].count)
            }
            return min(210, max(76, CGFloat(maxLen) * 8.5 + 26))
        }

        return ScrollView(.horizontal, showsIndicators: true) {
            VStack(alignment: .leading, spacing: 0) {
                // Header Row
                HStack(spacing: 0) {
                    ForEach(headers.indices, id: \.self) { idx in
                        inlineMarkdownText(headers[idx])
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundColor(PGTheme.primaryText)
                            .frame(width: colWidths[idx], alignment: .leading)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 8)
                        if idx < headers.count - 1 {
                            Rectangle()
                                .fill(PGTheme.subtleBorder)
                                .frame(width: 0.6)
                        }
                    }
                }
                .background(PGTheme.codeHeaderBackground)

                Rectangle()
                    .fill(PGTheme.hairlineBorder)
                    .frame(height: 0.7)

                // Body Rows
                ForEach(rows.indices, id: \.self) { rIdx in
                    let row = rows[rIdx]
                    HStack(alignment: .top, spacing: 0) {
                        ForEach(headers.indices, id: \.self) { cIdx in
                            let cell = cIdx < row.count ? row[cIdx] : ""
                            inlineMarkdownText(cell)
                                .font(.system(size: 13))
                                .foregroundColor(PGTheme.proseText)
                                .lineSpacing(2)
                                .frame(width: colWidths[cIdx], alignment: .leading)
                                .padding(.horizontal, 10)
                                .padding(.vertical, 7)
                            if cIdx < headers.count - 1 {
                                Rectangle()
                                    .fill(PGTheme.subtleBorder)
                                    .frame(width: 0.6)
                            }
                        }
                    }
                    .background(rIdx % 2 == 1 ? PGTheme.elevatedSurface.opacity(0.45) : PGTheme.cardBackground)

                    if rIdx < rows.count - 1 {
                        Rectangle()
                            .fill(PGTheme.subtleBorder)
                            .frame(height: 0.6)
                    }
                }
            }
            .background(PGTheme.cardBackground)
            .cornerRadius(12)
            .overlay(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .stroke(PGTheme.subtleBorder, lineWidth: 0.8)
            )
        }
        .padding(.vertical, 2)
    }

    private func codeBlockView(id: Int, language: String, code: String) -> some View {
        let lowerLang = language.lowercased()
        let isHTML = lowerLang == "html" || lowerLang == "htm" || code.trimmingCharacters(in: .whitespacesAndNewlines).lowercased().hasPrefix("<!doctype html")

        return VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 8) {
                Text(language.isEmpty ? "code" : language)
                    .font(.system(size: 11, weight: .medium, design: .monospaced))
                    .foregroundColor(PGTheme.tertiaryText)

                Spacer()

                if isHTML {
                    Button(action: {
                        htmlPreview = HTMLPreviewPayload(title: "HTML 实时预览", html: code)
                    }) {
                        HStack(spacing: 3) {
                            Image(systemName: "play.fill")
                            Text("预览")
                        }
                        .font(.system(size: 11, weight: .medium))
                        .foregroundColor(PGTheme.controlBlue)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 3)
                        .background(PGTheme.cardBackground)
                        .cornerRadius(6)
                        .overlay(
                            RoundedRectangle(cornerRadius: 6)
                                .stroke(PGTheme.subtleBorder, lineWidth: 0.6)
                        )
                    }
                    .buttonStyle(.plain)
                }

                Button(action: {
                    UIPasteboard.general.string = code
                    copiedBlockID = id
                    DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
                        if copiedBlockID == id { copiedBlockID = nil }
                    }
                }) {
                    HStack(spacing: 3) {
                        Image(systemName: copiedBlockID == id ? "checkmark" : "doc.on.doc")
                        Text(copiedBlockID == id ? "已复制" : "复制")
                    }
                    .font(.system(size: 11, weight: .medium))
                    .foregroundColor(copiedBlockID == id ? PGTheme.accentEmerald : PGTheme.secondaryText)
                    .padding(.horizontal, 7)
                    .padding(.vertical, 3)
                    .background(PGTheme.cardBackground)
                    .cornerRadius(6)
                    .overlay(
                        RoundedRectangle(cornerRadius: 6)
                            .stroke(PGTheme.subtleBorder, lineWidth: 0.6)
                    )
                }
                .buttonStyle(.plain)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 7)
            .background(PGTheme.codeHeaderBackground)

            ScrollView(.horizontal, showsIndicators: true) {
                Text(code)
                    .font(.system(size: 12.5, design: .monospaced))
                    .foregroundColor(PGTheme.codeText)
                    .padding(12)
                    .fixedSize(horizontal: true, vertical: true)
            }
        }
        .background(PGTheme.codeBackground)
        .cornerRadius(12)
        .overlay(
            RoundedRectangle(cornerRadius: 12)
                .stroke(PGTheme.subtleBorder, lineWidth: 0.7)
        )
    }

    private func headingFont(_ level: Int) -> Font {
        switch level {
        case 1: return .system(size: 19, weight: .bold)
        case 2: return .system(size: 17, weight: .semibold)
        default: return .system(size: 15.5, weight: .semibold)
        }
    }

    private func inlineMarkdownText(_ raw: String) -> Text {
        if !raw.contains("*") && !raw.contains("`") && !raw.contains("[") && !raw.contains("_") && !raw.contains("~") {
            return Text(raw)
        }
        let options = AttributedString.MarkdownParsingOptions(
            interpretedSyntax: .inlineOnlyPreservingWhitespace
        )
        if let attr = try? AttributedString(markdown: raw, options: options) {
            return Text(attr)
        }
        return Text(raw)
    }
}
