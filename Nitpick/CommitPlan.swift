import Foundation

/// Only a snapshot taken alongside the visible diff may be confirmed. The
/// sheet retains it across automatic refreshes, even when file names match.
nonisolated struct CommitSnapshot: Equatable, Sendable {
    enum Change: Equatable, Sendable {
        case file(blob: String, mode: UInt32, inode: UInt64, seconds: Int, nanos: Int)
        case deletion
    }

    let worktreePath: String
    let gitDirectory: String
    let reviewIdentity: ReviewIdentity
    let branchRef: String
    let parent: String?
    let indexDigest: Data?
    let changes: [String: Change]

    var branch: String { String(branchRef.dropFirst("refs/heads/".count)) }
}

nonisolated struct CommitIdentity: Equatable, Sendable {
    let name: String
    let email: String

    init(name: String, email: String) {
        self.name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        self.email = email.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    var isValid: Bool {
        [name, email].allSatisfy {
            !$0.isEmpty && $0.rangeOfCharacter(from: .controlCharacters.union(.init(charactersIn: "<>"))) == nil
        }
    }
}
