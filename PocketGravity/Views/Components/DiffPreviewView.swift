import SwiftUI

/// Compact, iOS 15-compatible unified diff preview with red/green semantic line tinting.
struct DiffPreviewView: View {
    let diffText: String
    var summary: String? = nil
    var maxHeight: CGFloat = 190

    private enum DiffLineKind {
        case header
        case addition
        case deletion
        case context
    }

    private struct DiffLine: Identifiable {
        let id: Int
        let text: String
        let kind: DiffLineKind
    }

    private var parsedLines: [DiffLine] {
        let rawLines = diffText.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        return rawLines.enumerated().map { idx, line in
            let kind: DiffLineKind
            if line.hasPrefix("@@") || line.hasPrefix("--- ") || line.hasPrefix("+++ ") {
                kind = .header
            } else if line.hasPrefix("+") {
                kind = .addition
            } else if line.hasPrefix("-") {
                kind = .deletion
            } else {
                kind = .context
            }
            return DiffLine(id: idx, text: line, kind: kind)
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if let summary = summary, !summary.isEmpty {
                HStack(spacing: 6) {
                    Image(systemName: "doc.text.magnifyingglass")
                        .font(.system(size: 10.5, weight: .semibold))
                        .foregroundColor(PGTheme.accentCyan)
                    Text("变更预览")
                        .font(.system(size: 10.5, weight: .semibold))
                        .foregroundColor(PGTheme.secondaryText)
                    Spacer()
                    Text(summary)
                        .font(.system(size: 10.5, weight: .bold, design: .monospaced))
                        .foregroundColor(PGTheme.accentEmerald)
                }
                .padding(.horizontal, 9)
                .padding(.vertical, 5)
                .background(PGTheme.elevatedSurface)
                .overlay(
                    Rectangle()
                        .fill(PGTheme.subtleBorder)
                        .frame(height: 1),
                    alignment: .bottom
                )
            }

            ScrollView([.vertical, .horizontal], showsIndicators: true) {
                VStack(alignment: .leading, spacing: 1) {
                    ForEach(parsedLines) { line in
                        Text(line.text.isEmpty ? " " : line.text)
                            .font(.system(size: 11, design: .monospaced))
                            .foregroundColor(textColor(for: line.kind))
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 1.5)
                            .background(backgroundColor(for: line.kind))
                    }
                }
                .padding(.vertical, 4)
                .textSelection(.enabled)
            }
            .frame(maxHeight: maxHeight)
            .background(PGTheme.codeBackground)
        }
        .cornerRadius(8)
        .overlay(
            RoundedRectangle(cornerRadius: 8)
                .stroke(PGTheme.subtleBorder, lineWidth: 1)
        )
    }

    private func textColor(for kind: DiffLineKind) -> Color {
        switch kind {
        case .header:
            return PGTheme.accentIndigo
        case .addition:
            return PGTheme.accentEmerald
        case .deletion:
            return PGTheme.accentRose
        case .context:
            return Color.white.opacity(0.76)
        }
    }

    private func backgroundColor(for kind: DiffLineKind) -> Color {
        switch kind {
        case .header:
            return PGTheme.diffHeaderBackground
        case .addition:
            return PGTheme.diffAddBackground
        case .deletion:
            return PGTheme.diffRemoveBackground
        case .context:
            return Color.clear
        }
    }
}
