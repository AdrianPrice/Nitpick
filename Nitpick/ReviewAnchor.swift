import Foundation

nonisolated enum AnchorStatus: Sendable {
    case unchanged, changed, missing
}

nonisolated struct ReviewAnchor: Sendable {
    let status: AnchorStatus
    let context: [DiffLine]
    var lineIDs: Set<UUID> = []

    static let missing = Self(status: .missing, context: [])

    static func context(for lines: [DiffLine], in hunk: [DiffLine]) -> [DiffLine] {
        guard let first = lines.first, let last = lines.last,
              let a = hunk.firstIndex(of: first), let b = hunk.lastIndex(of: last), a <= b else { return [] }
        return Array(hunk[max(0, a - 2)...min(hunk.count - 1, b + 2)])
    }

    /// A stale line number is useful for showing a comparison. It is never enough to
    /// attach the original note to new code. Require a unique, same-side quote.
    static func locate(_ comment: LineComment, in file: DiffFile, base: String?) -> Self {
        let quote = comment.hunkContext
        let selection = Set(comment.selectedLines.map(\.id))
        let offsets = quote.indices.filter { selection.contains(quote[$0].id) }
        guard let start = comment.selectedLines.first, !offsets.isEmpty,
              offsets.count == selection.count else { return .missing }
        let oldSide = start.newLineNumber == nil
        var candidate: Self?
        var comparison: Self?
        for hunk in file.hunks {
            let lines = hunk.lines
            for i in lines.indices {
                let line = lines[i]
                let samePosition = oldSide
                    ? line.oldLineNumber == start.oldLineNumber
                    : line.newLineNumber == start.newLineNumber
                if samePosition {
                    comparison = Self(status: .changed, context: context(for: [line], in: lines))
                }
                guard line.type == quote[0].type, line.content == quote[0].content,
                      i + quote.count <= lines.count else { continue }
                let slice = lines[i..<(i + quote.count)]
                guard zip(slice, quote).allSatisfy({ $0.type == $1.type && $0.content.utf8.elementsEqual($1.content.utf8) }) else {
                    continue
                }
                guard candidate == nil else { return .missing } // ambiguous
                let ids = Set(offsets.map { lines[i + $0].id })
                candidate = comment.baseRevision == base
                    ? Self(status: .unchanged, context: Array(slice), lineIDs: ids)
                    : Self(status: .changed, context: Array(slice))
            }
        }
        return candidate ?? comparison ?? .missing
    }
}
