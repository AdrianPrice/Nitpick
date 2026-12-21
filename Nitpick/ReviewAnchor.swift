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
              let lower = hunk.firstIndex(of: first), let upper = hunk.lastIndex(of: last), lower <= upper else { return [] }
        return Array(hunk[max(0, lower - 2)...min(hunk.count - 1, upper + 2)])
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
            for index in lines.indices {
                let line = lines[index]
                let samePosition = oldSide
                    ? line.oldLineNumber == start.oldLineNumber
                    : line.newLineNumber == start.newLineNumber
                if samePosition {
                    comparison = Self(status: .changed, context: context(for: [line], in: lines))
                }
                guard line.type == quote[0].type, line.content == quote[0].content,
                      index + quote.count <= lines.count else { continue }
                let slice = lines[index..<(index + quote.count)]
                guard zip(slice, quote).allSatisfy({ $0.type == $1.type && $0.content.utf8.elementsEqual($1.content.utf8) }) else {
                    continue
                }
                guard candidate == nil else { return .missing } // ambiguous
                let ids = Set(offsets.map { lines[index + $0].id })
                let sameRange = zip(offsets, comment.selectedLines).allSatisfy { offset, original in
                    let current = lines[index + offset]
                    return oldSide ? current.oldLineNumber == original.oldLineNumber
                                   : current.newLineNumber == original.newLineNumber
                }
                candidate = comment.baseRevision == base && sameRange
                    ? Self(status: .unchanged, context: Array(slice), lineIDs: ids)
                    : Self(status: .changed, context: Array(slice))
            }
        }
        return candidate ?? comparison ?? .missing
    }
}
