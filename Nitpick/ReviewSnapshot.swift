import Foundation
import SwiftGitX
import Darwin

nonisolated struct ReviewSnapshot: Sendable {
    let identity: ReviewIdentity
    let worktree: Worktree
    let baseRevision: String?
    let commits: [CommitInfo]
    let files: [DiffFile]
    let fingerprints: [String: String]
    var commit: CommitSnapshot?
    var commitBlock: String?
}

extension GitService {
    /// Keep I/O, synthetic diffs and fingerprinting off the UI actor. The caller publishes
    /// this result in one step only if it still owns the selected checkout and target.
    func reviewSnapshot(worktree: Worktree, target: DiffTarget) throws -> ReviewSnapshot {
        try Task.checkCancellation()
        let path = worktree.path
        let current = try listWorktrees(repoPath: path).first { $0.path == path }
        guard let current else { throw GitError.commandFailed("The selected worktree is unavailable.") }
        let repo = try SwiftGitX.Repository.open(at: URL(fileURLWithPath: path))
        let head = try repo.isHEADUnborn ? nil : repo.HEAD.target.id.hex
        let branch = repo.isHEADDetached ? "detached:\(head ?? "")" : current.branch
        let identity = try ReviewIdentity(checkout: path, branch: branch, gitDirectory: repo.path)
        var commits = try head == nil ? [] : listCommits(worktreePath: path)
        var files: [DiffFile]
        var fingerprints: [String: String] = [:]
        let base: String?
        var commit: CommitSnapshot?
        var commitBlock: String?
        switch target {
        case .comparison(let range):
            files = try diffComparison(at: path, range: range)
            base = range.headID
            for file in files { fingerprints[file.path] = target.id }
        case .commit(let info):
            files = try diffCommit(worktreePath: path, commitId: info.id)
            if !commits.contains(where: { $0.id == info.id }) { commits.append(info) }
            base = info.id
            // A Git commit already identifies its complete tree, including mode and binary blobs.
            for file in files { fingerprints[file.path] = info.id }
        case .workingTree:
            base = head
            do { commit = try commitSnapshot(worktreePath: path) }
            catch { commitBlock = error.localizedDescription }
            files = try diff(worktreePath: path)
            let statuses = try status(worktreePath: path)
            let statusByPath = Dictionary(statuses, uniquingKeysWith: { first, _ in first })
            let paths = Set(files.map(\.path))
            let root = URL(fileURLWithPath: path)
            for index in files.indices {
                try Task.checkCancellation()
                let name = files[index].path
                if let status = statusByPath[name] { files[index].status = status }
                let needsBytes = files[index].isBinary || files[index].hunks.isEmpty || files[index].status == .untracked
                let metadata = WorkingFile(at: root.appending(path: name), readContent: needsBytes)
                fingerprints[name] = metadata.fingerprint(file: files[index], head: head)
            }
            for (name, status) in statusByPath where !paths.contains(name) {
                try Task.checkCancellation()
                let metadata = WorkingFile(at: root.appending(path: name))
                let file = metadata.syntheticDiff(path: name, status: status)
                files.append(file)
                fingerprints[name] = metadata.fingerprint(file: file, head: head)
            }
            if let initial = commit {
                // A known stale result is unsafe for both Commit and Copy.
                guard initial.reviewIdentity == identity else {
                    throw GitError.commandFailed("The repository changed while loading. Refresh to review it.")
                }
                try validateDisplayedCommit(initial)
            }
        }

        let latest = try SwiftGitX.Repository.open(at: URL(fileURLWithPath: path))
        let finalHead = try latest.isHEADUnborn ? nil : latest.HEAD.target.id.hex
        guard head == finalHead, repo.isHEADDetached == latest.isHEADDetached,
              identity == (try ReviewIdentity(checkout: path, branch: branch, gitDirectory: latest.path)),
              current.branch == (try listWorktrees(repoPath: path).first { $0.path == path })?.branch else {
            throw GitError.commandFailed("The checkout changed during refresh. Refresh again to review it.")
        }
        try Task.checkCancellation()
        return ReviewSnapshot(identity: identity, worktree: current, baseRevision: base,
                              commits: commits, files: files.sorted { $0.path < $1.path },
                              fingerprints: fingerprints, commit: commit, commitBlock: commitBlock)
    }
}

/// Only read regular files and the literal link destination. Never open the destination,
/// block on special files, or allocate an unbounded string/line array for a new file.
private nonisolated struct WorkingFile {
    private static let maxBytes = 1_048_576
    private let url: URL
    private var info = stat()
    private let exists: Bool

    private var content: Data?

    init(at url: URL, readContent: Bool = true) {
        self.url = url
        exists = lstat(url.path, &info) == 0
        if readContent { content = bytes() }
    }

    private var kind: mode_t { info.st_mode & S_IFMT }

    private func bytes() -> Data? {
        guard exists else { return nil }
        if kind == S_IFLNK {
            return try? Data(FileManager.default.destinationOfSymbolicLink(atPath: url.path).utf8)
        }
        guard kind == S_IFREG, info.st_size <= Self.maxBytes else { return nil }
        let descriptor = open(url.path, O_RDONLY | O_NOFOLLOW_ANY | O_NONBLOCK | O_CLOEXEC)
        guard descriptor >= 0 else { return nil }
        let handle = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
        defer { try? handle.close() }
        var current = stat()
        guard fstat(descriptor, &current) == 0, current.st_mode & S_IFMT == S_IFREG,
              info.st_ino == current.st_ino, current.st_size <= Self.maxBytes else { return nil }
        do {
            let data = try handle.read(upToCount: Self.maxBytes + 1) ?? Data()
            return data.count == current.st_size ? data : nil
        } catch {
            return nil
        }
    }

    func syntheticDiff(path: String, status: FileStatus) -> DiffFile {
        var file = DiffFile(path: path, status: status, hunks: [])
        let limit = "Preview is limited to 1 MiB, 10,000 lines, and 16 KiB per line."
        guard let data = content else {
            file.previewUnavailableReason = info.st_size > Self.maxBytes ? limit : "This file is unavailable for preview."
            return file
        }
        guard !data.contains(0), let text = String(data: data, encoding: .utf8) else {
            return DiffFile(path: path, status: status, hunks: [], isBinary: true)
        }
        guard !text.isEmpty else { return file }
        var rows = text.replacingOccurrences(of: "\r\n", with: "\n")
            .split(separator: "\n", maxSplits: 10_001, omittingEmptySubsequences: false)
        if rows.last?.isEmpty == true { rows.removeLast() }
        guard rows.count <= 10_000, rows.allSatisfy({ $0.utf8.count <= 16_384 }) else {
            file.previewUnavailableReason = limit
            return file
        }
        let lines = rows.enumerated().map {
            DiffLine(type: .added, content: String($0.element), oldLineNumber: nil, newLineNumber: $0.offset + 1)
        }
        file.hunks = [DiffHunk(oldStart: 0, oldCount: 0, newStart: 1, newCount: lines.count,
                               header: kind == S_IFLNK ? "(symbolic link)" : "(new file)", lines: lines)]
        return file
    }

    func fingerprint(file: DiffFile, head: String?) -> String {
        var bytes = Data("\(head ?? "")\0\(file.status.rawValue)\0\(info.st_mode)\0".utf8)
        if file.isBinary || file.hunks.isEmpty || file.status == .untracked {
            if let content {
                bytes.append(content)
            } else if exists {
                // Large files are intentionally never read here. Invalidate on replacement or modification.
                let time = info.st_ctimespec
                bytes.append(Data("\(info.st_ino):\(info.st_size):\(time.tv_sec):\(time.tv_nsec)".utf8))
            }
        }
        for hunk in file.hunks {
            bytes.append(Data("\(hunk.id)\0\(hunk.header)\0\(hunk.eofNote ?? "")\0".utf8))
            for line in hunk.lines {
                switch line.type {
                case .context: bytes.append(32)
                case .added: bytes.append(43)
                case .removed: bytes.append(45)
                }
                bytes.append(contentsOf: line.content.utf8)
                bytes.append(0)
            }
        }
        return ReviewStore.digest(bytes)
    }
}
