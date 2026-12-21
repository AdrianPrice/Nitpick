import SwiftUI

struct SideBySideDiffView: View {
    let file: DiffFile
    let state: AppState
    var reattachHandler: (([DiffLine], DiffFile, [DiffLine]) -> Void)?

    var body: some View {
        DiffReviewView(file: file, state: state, split: true, reattachHandler: reattachHandler)
    }
}

extension DiffLayout {
    /// Pair runs by visual row. Empty cells have no hit target, and context
    /// appears in both columns but refers to a single source line.
    static func pairs(_ lines: [DiffLine], hunk: Int, offset: Int) -> [Row] {
        var result: [Row] = []
        var index = 0
        while index < lines.count {
            if lines[index].type == .context {
                result.append(Row(hunk: hunk, left: offset + index, right: offset + index))
                index += 1
                continue
            }
            let removed = index
            while index < lines.count, lines[index].type == .removed { index += 1 }
            let added = index
            while index < lines.count, lines[index].type == .added { index += 1 }
            for pair in 0..<max(added - removed, index - added) {
                result.append(Row(hunk: hunk,
                                  left: removed + pair < added ? offset + removed + pair : nil,
                                  right: added + pair < index ? offset + added + pair : nil))
            }
        }
        return result
    }
}
