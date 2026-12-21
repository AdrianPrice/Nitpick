import AppKit

enum PromptGenerator {
    static func generate(
        repoName: String, worktree: Worktree, comments: [LineComment], preamble: String,
        context: PromptContext = .surrounding
    ) -> String {
        guard !comments.isEmpty else { return "" }
        var parts: [String] = []
        let introduction = preamble.trimmingCharacters(in: .whitespacesAndNewlines)
        if !introduction.isEmpty { parts.append(introduction) }
        let count = Set(comments.map(\.filePath)).count
        parts.append("""
        Repository: \(repoName)
        Branch: \(worktree.branch)
        Files with feedback: \(count) | Requests: \(comments.count)
        """)
        let groups = Dictionary(grouping: comments, by: { $0.diffTarget.id })
        let targets = groups.keys.sorted { ($0 == "working-tree" ? 0 : 1, $0) < ($1 == "working-tree" ? 0 : 1, $1) }
        for id in targets {
            guard let notes = groups[id], let first = notes.first else { continue }
            switch first.diffTarget {
            case .workingTree:
                parts.append("# Uncommitted changes" + (first.baseRevision.map { " against \($0)" } ?? ""))
            case .commit(let info):
                parts.append("# Commit \(info.id) — \(info.summary)")
            case .comparison(let range):
                parts.append("# Branch \(range.label) (merge base \(range.mergeBaseID), head \(range.headID))")
            }
            let files = Dictionary(grouping: notes, by: \.filePath)
            for path in files.keys.sorted() {
                parts.append("## " + path.debugDescription)
                let ordered = (files[path] ?? []).sorted { ($0.startLineNumber ?? 0) < ($1.startLineNumber ?? 0) }
                parts.append(contentsOf: requests(ordered, context: context))
            }
        }
        return parts.joined(separator: "\n\n") + "\n"
    }

    private struct SourceRow {
        let line: DiffLine
        var selected: Bool

        func matches(_ other: Self) -> Bool {
            line.type == other.line.type && line.oldLineNumber == other.line.oldLineNumber
                && line.newLineNumber == other.line.newLineNumber
                && line.content.utf8.elementsEqual(other.line.content.utf8)
        }
    }

    private static func requests(_ notes: [LineComment], context: PromptContext) -> [String] {
        var parts: [String] = []
        var rows: [SourceRow] = []
        for note in notes {
            let selection = Set(note.selectedLines.map(\.id))
            let source = context == .surrounding ? note.hunkContext : note.selectedLines
            let next = source.map { SourceRow(line: $0, selected: selection.contains($0.id)) }
            if context == .surrounding, let first = next.first,
               let offset = rows.lastIndex(where: { $0.matches(first) }),
               zip(rows[offset...], next).allSatisfy({ $0.matches($1) }) {
                // Quotes can have fresh UUIDs after a refresh. Only merge exact
                // overlaps at the same old/new coordinates and preserve all marks.
                for (index, row) in next.enumerated() {
                    if offset + index >= rows.count { rows.append(row) }
                    else if row.selected { rows[offset + index].selected = true }
                }
            } else if context != .none {
                if !rows.isEmpty { parts.append(excerpt(rows)) }
                rows = next
            }
            let first = note.startLineNumber.map(String.init) ?? "?"
            let last = note.endLineNumber.map(String.init) ?? first
            let side = note.selectedLines.first?.newLineNumber == nil ? "old" : "new"
            let lines = first == last ? "line \(first)" : "lines \(first)–\(last)"
            let label = String(note.id.uuidString.prefix(8))
            parts.append("### Request \(label) · \(side) \(lines)\n\(note.text)")
        }
        if !rows.isEmpty { parts.append(excerpt(rows)) }
        return parts
    }

    private static func excerpt(_ rows: [SourceRow]) -> String {
        let source = rows.map { row in
            let mark = row.selected ? ">" : " "
            let symbol = row.line.type == .added ? "+" : row.line.type == .removed ? "-" : " "
            return "\(mark)\(symbol) \(row.line.content)"
        }.joined(separator: "\n")
        let longest = source.split(whereSeparator: { $0 != "`" }).map(\.count).max() ?? 0
        let fence = String(repeating: "`", count: max(3, longest + 1))
        return "Source excerpt (> marks selection)\n\(fence)\n\(source)\n\(fence)"
    }

    static func copyToClipboard(_ text: String) -> Bool {
        let board = NSPasteboard.general
        board.clearContents()
        return board.setString(text, forType: .string)
    }
}
