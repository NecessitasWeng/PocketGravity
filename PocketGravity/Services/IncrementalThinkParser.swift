import Foundation

/// O(1)-amortized incremental streaming parser for inline `<think>...</think>` blocks.
/// Avoids O(N^2) rescanning of the full accumulated message on every SSE token delta,
/// while accurately handling tag boundaries split arbitrarily across chunks.
struct IncrementalThinkParser {
    private static let openTag = "<think>"
    private static let closeTag = "</think>"

    private var insideThink = false
    private var pendingBuffer = ""
    private var hasSeenThoughtBlock = false

    private(set) var thought: String = ""
    private(set) var visible: String = ""

    mutating func append(_ chunk: String) {
        guard !chunk.isEmpty else { return }
        pendingBuffer.append(chunk)

        while !pendingBuffer.isEmpty {
            let targetTag = insideThink ? Self.closeTag : Self.openTag

            if let range = pendingBuffer.range(of: targetTag) {
                let before = String(pendingBuffer[..<range.lowerBound])
                emitSegment(before, isThought: insideThink)
                pendingBuffer.removeSubrange(..<range.upperBound)

                if insideThink {
                    insideThink = false
                } else {
                    insideThink = true
                    if hasSeenThoughtBlock && !thought.isEmpty && !thought.hasSuffix("\n") {
                        thought.append("\n")
                    }
                    hasSeenThoughtBlock = true
                }
            } else {
                // Keep only the longest trailing suffix that could be the start of `targetTag`
                let holdCount = longestTagPrefixSuffixLength(in: pendingBuffer, target: targetTag)
                let flushCount = pendingBuffer.count - holdCount
                if flushCount > 0 {
                    let splitIdx = pendingBuffer.index(pendingBuffer.startIndex, offsetBy: flushCount)
                    let safePart = String(pendingBuffer[..<splitIdx])
                    emitSegment(safePart, isThought: insideThink)
                    pendingBuffer.removeSubrange(..<splitIdx)
                }
                break
            }
        }
    }

    mutating func finish() {
        guard !pendingBuffer.isEmpty else { return }
        emitSegment(pendingBuffer, isThought: insideThink)
        pendingBuffer = ""
    }

    var trimmedThought: String {
        thought.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    var trimmedVisible: String {
        visible.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private mutating func emitSegment(_ segment: String, isThought: Bool) {
        guard !segment.isEmpty else { return }
        if isThought {
            thought.append(segment)
        } else {
            // Trim leading newlines directly following a closing </think> tag when visible is still empty
            if visible.isEmpty {
                let cleaned = segment.drop(while: { $0 == "\n" || $0 == "\r" })
                visible.append(contentsOf: cleaned)
            } else {
                visible.append(segment)
            }
        }
    }

    private func longestTagPrefixSuffixLength(in text: String, target: String) -> Int {
        let maxCheck = min(text.count, target.count - 1)
        guard maxCheck > 0 else { return 0 }
        for len in stride(from: maxCheck, through: 1, by: -1) {
            if text.hasSuffix(target.prefix(len)) {
                return len
            }
        }
        return 0
    }
}
