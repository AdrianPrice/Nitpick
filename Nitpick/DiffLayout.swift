import Foundation

/// Source offsets always refer to the original, unified diff. Display offsets
/// refer to the rows a user can point at, including paired replacements.
struct DiffLayout {
    enum Column { case unified, old, new }

    struct Position: Equatable {
        let row: Int
        let column: Column
    }

    struct Row {
        let hunk: Int
        let left: Int?
        let right: Int?

        func offset(_ column: Column) -> Int? { column == .new ? right : left }
    }

    struct Selection {
        let lines: [DiffLine]
        let hunk: Int
        let limited: Bool
    }

    let split: Bool
    let lines: [DiffLine]
    let rows: [Row]
    let hunkRows: [Range<Int>]
    let rowForLine: [UUID: Int]

    init(file: DiffFile, split: Bool) {
        self.split = split
        lines = file.allLines
        var rows: [Row] = []
        var ranges: [Range<Int>] = []
        var offset = 0
        for (index, hunk) in file.hunks.enumerated() {
            let start = rows.count
            if split {
                rows += Self.pairs(hunk.lines, hunk: index, offset: offset)
            } else {
                rows += hunk.lines.indices.map { Row(hunk: index, left: offset + $0, right: nil) }
            }
            ranges.append(start..<rows.count)
            offset += hunk.lines.count
        }
        self.rows = rows
        self.hunkRows = ranges
        var positions: [UUID: Int] = [:]
        for (index, row) in rows.enumerated() {
            if let left = row.left { positions[lines[left].id] = index }
            if let right = row.right { positions[lines[right].id] = index }
        }
        rowForLine = positions
    }

    func position(at row: Int, preferring column: Column) -> Position? {
        guard rows.indices.contains(row) else { return nil }
        if !split { return Position(row: row, column: .unified) }
        let preferred: Column = column == .old ? .old : .new
        let chosen = rows[row].offset(preferred) == nil ? (preferred == .old ? Column.new : .old) : preferred
        return Position(row: row, column: chosen)
    }

    /// Both mouse and keyboard start on a particular cell. Extending a
    /// selection never crosses hunks or switches from old to new source.
    func selection(from start: Position, through end: Int) -> Selection? {
        guard rows.indices.contains(start.row), let first = rows[start.row].offset(start.column) else { return nil }
        let hunk = rows[start.row].hunk
        let range = hunkRows[hunk]
        let last = min(max(end, range.lowerBound), range.upperBound - 1)
        var limited = end != last
        var old: Bool? = start.column == .unified ? nil : start.column == .old
        var selected: [DiffLine] = []
        for index in stride(from: start.row, through: last, by: last < start.row ? -1 : 1) {
            guard let offset = rows[index].offset(start.column) else { continue }
            let line = lines[offset]
            if start.column == .unified, line.type != .context {
                let removed = line.type == .removed
                if let old, removed != old {
                    limited = true
                    break
                }
                old = removed
            }
            selected.append(line)
        }
        if last < start.row { selected.reverse() }
        if old ?? (lines[first].type == .removed) {
            // The existing comment API prefers the new number when both are
            // present. Project old context only for the selected range.
            selected = selected.map { line in
                guard line.type == .context else { return line }
                return DiffLine(id: line.id, type: line.type, content: line.content,
                                oldLineNumber: line.oldLineNumber, newLineNumber: nil)
            }
        }
        return Selection(lines: selected, hunk: hunk, limited: limited)
    }
}

/// Build once for a comment change, instead of scanning all comments at each
/// line. Emit the note only after its last visible row.
struct DiffAnnotations {
    var byLine: [UUID: LineComment] = [:]
    var byLastRow: [Int: [LineComment]] = [:]
    var lastRow: [UUID: Int] = [:]

    init(layout: DiffLayout, comments: [LineComment]) {
        for comment in comments {
            var end: Int?
            for id in comment.lineIds {
                guard let row = layout.rowForLine[id] else { continue }
                byLine[id] = comment
                end = max(end ?? row, row)
            }
            if let end {
                byLastRow[end, default: []].append(comment)
                lastRow[comment.id] = end
            }
        }
    }
}
