import SwiftUI

/// Compact, iOS 15-compatible unified diff preview with Kettu-style sunken neutral surface,
/// crisp GitHub-style red/green line tinting, and optional full-diff expansion toggle.
struct DiffPreviewView: View {
    let diffText: String
    var fullDiffText: String? = nil
    var summary: String? = nil
    var maxHeight: CGFloat = 190

    @State private var showFullDiff: Bool = false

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

    private var hasExpandableFullDiff: Bool {
        guard let full = fullDiffText, !full.isEmpty else { return false }
        return full != diffText
    }

    private var activeSourceText: String {
        (showFullDiff && hasExpandableFullDiff) ? (fullDiffText ?? diffText) : diffText
    }

    private var parsedLines: [DiffLine] {
        let rawLines = activeSourceText.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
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
            if (summary?.isEmpty == false) || hasExpandableFullDiff {
                HStack(spacing: 6) {
                    Image(systemName: "doc.text.magnifyingglass")
                        .font(.system(size: 10.5, weight: .semibold))
                        .foregroundColor(PGTheme.tertiaryText)
                    Text("真实差异")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundColor(PGTheme.secondaryText)

                    if let summary = summary, !summary.isEmpty {
                        diffSummaryText(summary)
                    }

                    Spacer()

                    if hasExpandableFullDiff {
                        Button(action: {
                            withAnimation(.easeInOut(duration: 0.16)) {
                                showFullDiff.toggle()
                            }
                        }) {
                            Text(showFullDiff ? "收起" : "完整差异")
                                .font(.system(size: 10.5, weight: .semibold))
                                .foregroundColor(PGTheme.controlBlue)
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .background(PGTheme.codeHeaderBackground)
                .overlay(
                    Rectangle()
                        .fill(PGTheme.subtleBorder)
                        .frame(height: 0.6),
                    alignment: .bottom
                )
            }

            ScrollView([.vertical, .horizontal], showsIndicators: true) {
                VStack(alignment: .leading, spacing: 1) {
                    ForEach(parsedLines) { line in
                        Text(line.text.isEmpty ? " " : line.text)
                            .font(.system(size: 11.5, design: .monospaced))
                            .foregroundColor(textColor(for: line.kind))
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.horizontal, 9)
                            .padding(.vertical, 2)
                            .background(backgroundColor(for: line.kind))
                    }
                }
                .padding(.vertical, 5)
                .textSelection(.enabled)
            }
            .frame(maxHeight: showFullDiff ? min(maxHeight * 2.1, 380) : maxHeight)
            .background(PGTheme.codeBackground)
        }
        .cornerRadius(12)
        .overlay(
            RoundedRectangle(cornerRadius: 12)
                .stroke(PGTheme.subtleBorder, lineWidth: 0.7)
        )
    }

    @ViewBuilder
    private func diffSummaryText(_ summary: String) -> some View {
        let parts = summary.split(separator: " ").map(String.init)
        HStack(spacing: 5) {
            ForEach(parts, id: \.self) { part in
                Text(part)
                    .font(.system(size: 11, weight: .semibold, design: .monospaced))
                    .foregroundColor(
                        part.hasPrefix("+") ? PGTheme.accentEmerald
                        : (part.hasPrefix("-") ? PGTheme.dangerStrong : PGTheme.secondaryText)
                    )
            }
        }
    }

    private func textColor(for kind: DiffLineKind) -> Color {
        switch kind {
        case .header:
            return PGTheme.tertiaryText
        case .addition:
            return PGTheme.accentEmerald
        case .deletion:
            return PGTheme.dangerStrong
        case .context:
            return PGTheme.secondaryText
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
