import Foundation

// MARK: - Core Data Models

nonisolated enum FileStatus: String, Hashable, Sendable {
    case added = "A"
    case modified = "M"
    case deleted = "D"
    case renamed = "R"
    case untracked = "?"
    case conflicted = "U"

    var label: String {
        switch self {
        case .added: return "Added"
        case .modified: return "Modified"
        case .deleted: return "Deleted"
        case .renamed: return "Renamed"
        case .untracked: return "Untracked"
        case .conflicted: return "Conflicted"
        }
    }

    var symbol: String {
        switch self {
        case .added: return "plus.circle.fill"
        case .modified: return "pencil.circle.fill"
        case .deleted: return "minus.circle.fill"
        case .renamed: return "arrow.right.circle.fill"
        case .untracked: return "questionmark.circle.fill"
        case .conflicted: return "exclamationmark.triangle.fill"
        }
    }
}

nonisolated enum DiffLineType: Hashable, Codable, Sendable {
    case context
    case added
    case removed
}

nonisolated struct DiffLine: Identifiable, Hashable, Codable, Sendable {
    let id: UUID
    let type: DiffLineType
    let content: String
    let oldLineNumber: Int?
    let newLineNumber: Int?

    init(id: UUID = UUID(), type: DiffLineType, content: String, oldLineNumber: Int?, newLineNumber: Int?) {
        self.id = id
        self.type = type
        self.content = content
        self.oldLineNumber = oldLineNumber
        self.newLineNumber = newLineNumber
    }

    func hash(into hasher: inout Hasher) {
        hasher.combine(id)
    }

    static func == (lhs: DiffLine, rhs: DiffLine) -> Bool {
        lhs.id == rhs.id
    }
}

nonisolated struct DiffHunk: Identifiable, Sendable {
    let id: String  // stable ID based on hunk position
    let oldStart: Int
    let oldCount: Int
    let newStart: Int
    let newCount: Int
    let header: String
    var lines: [DiffLine]
    let eofNote: String?

    init(oldStart: Int, oldCount: Int, newStart: Int, newCount: Int, header: String, lines: [DiffLine], eofNote: String? = nil) {
        self.id = "\(oldStart):\(oldCount):\(newStart):\(newCount)"
        self.oldStart = oldStart
        self.oldCount = oldCount
        self.newStart = newStart
        self.newCount = newCount
        self.header = header
        self.lines = lines
        self.eofNote = eofNote
    }
}

nonisolated struct DiffFile: Identifiable, Sendable {
    let id: String  // stable ID based on file path
    let path: String
    var status: FileStatus
    let isBinary: Bool
    var previewUnavailableReason: String?
    var hunks: [DiffHunk]

    init(path: String, status: FileStatus, hunks: [DiffHunk], isBinary: Bool = false) {
        self.id = path
        self.path = path
        self.status = status
        self.isBinary = isBinary
        self.hunks = hunks
    }

    var displayLimitReason: String? {
        if let previewUnavailableReason { return previewUnavailableReason }
        var count = 0
        var bytes = 0
        for hunk in hunks {
            count += hunk.lines.count
            if count > 10_000 { return "This diff exceeds the 10,000-line preview limit." }
            for line in hunk.lines {
                let length = line.content.utf8.count
                if length > 16_384 { return "A line exceeds the 16 KiB preview limit." }
                bytes += length
                if bytes > 1_048_576 { return "This diff exceeds the 1 MiB preview limit." }
            }
        }
        return nil
    }

    var allLines: [DiffLine] {
        hunks.flatMap(\.lines)
    }

    var addedCount: Int {
        hunks.flatMap(\.lines).filter { $0.type == .added }.count
    }

    var removedCount: Int {
        hunks.flatMap(\.lines).filter { $0.type == .removed }.count
    }

    /// A hash of the diff content, used to detect changes between refreshes.
    var diffContentHash: Int {
        var hasher = Hasher()
        for hunk in hunks {
            hasher.combine(hunk.header)
            hasher.combine(hunk.eofNote)
            for line in hunk.lines {
                hasher.combine(line.type)
                hasher.combine(line.content)
            }
        }
        return hasher.finalize()
    }
}

nonisolated struct Worktree: Identifiable, Hashable, Sendable {
    let id: String  // path-based stable ID
    let path: String
    let branch: String
    let isMain: Bool
    let commitUnavailableReason: String?

    init(path: String, branch: String, isMain: Bool, commitUnavailableReason: String? = nil) {
        self.id = path
        self.path = path
        self.branch = branch
        self.isMain = isMain
        self.commitUnavailableReason = commitUnavailableReason
    }

    func hash(into hasher: inout Hasher) {
        hasher.combine(path)
    }

    static func == (lhs: Worktree, rhs: Worktree) -> Bool {
        lhs.path == rhs.path
    }

    var displayName: String {
        if branch.isEmpty {
            return URL(fileURLWithPath: path).lastPathComponent
        }
        return branch
    }
}

struct Repository {
    let path: String
    var worktrees: [Worktree]

    var name: String {
        URL(fileURLWithPath: path).lastPathComponent
    }
}

// MARK: - Diff Target

/// What the diff is comparing: working tree changes or a specific commit vs its parent.
nonisolated enum DiffTarget: Hashable, Identifiable, Codable, Sendable {
    case workingTree
    case commit(CommitInfo)
    case comparison(BranchComparison)

    var id: String {
        switch self {
        case .workingTree: return "working-tree"
        case .commit(let info): return info.id
        case .comparison(let range): return "comparison:\(range.baseRef):\(range.mergeBaseID):\(range.headID)"
        }
    }

    var displayName: String {
        switch self {
        case .workingTree: return "Uncommitted"
        case .comparison(let range): return range.label
        case .commit(let info): return info.shortId + " " + info.summary
        }
    }

    var isWorkingTree: Bool {
        if case .workingTree = self { return true }
        return false
    }
}

/// Lightweight commit info, decoupled from SwiftGitX types.
nonisolated struct CommitInfo: Hashable, Identifiable, Codable, Sendable {
    let id: String        // full SHA hex
    let summary: String
    let message: String
    let date: Date
    let authorName: String

    var shortId: String { String(id.prefix(7)) }
}

// MARK: - Comment Model

nonisolated struct LineComment: Identifiable, Codable, Sendable {
    let id: UUID
    let fileId: String
    // Current render identifiers are rebuilt from the immutable quote on every load.
    var lineIds: Set<UUID>
    let selectedLines: [DiffLine]
    let baseRevision: String?
    var version: UUID
    var isResolved = false
    var lastCopiedAt: Date?
    var lastCopiedVersion: UUID?
    var wasCopied: Bool { lastCopiedVersion == version }
    let filePath: String
    let startLineNumber: Int?
    let endLineNumber: Int?
    let lineType: DiffLineType
    let lineContent: String       // first line's content (for display)
    var text: String
    let hunkContext: [DiffLine]   // all selected lines + surrounding context
    let diffTarget: DiffTarget    // which diff target this comment was made on

    init(
        id: UUID = UUID(),
        fileId: String,
        lineIds: Set<UUID>,
        filePath: String,
        startLineNumber: Int?,
        endLineNumber: Int?,
        lineType: DiffLineType,
        lineContent: String,
        text: String,
        hunkContext: [DiffLine],
        diffTarget: DiffTarget = .workingTree,
        selectedLines: [DiffLine]? = nil,
        baseRevision: String? = nil
    ) {
        self.id = id
        self.fileId = fileId
        self.lineIds = lineIds
        self.version = UUID()
        self.selectedLines = selectedLines ?? hunkContext.filter { lineIds.contains($0.id) }
        self.baseRevision = baseRevision
        self.filePath = filePath
        self.startLineNumber = startLineNumber
        self.endLineNumber = endLineNumber
        self.lineType = lineType
        self.lineContent = lineContent
        self.text = text
        self.hunkContext = hunkContext
        self.diffTarget = diffTarget
    }
}
