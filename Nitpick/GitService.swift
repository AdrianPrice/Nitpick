import Foundation
import SwiftGitX
import libgit2

// MARK: - Git Service (libgit2-based via SwiftGitX)

/// Type alias to avoid collision between our model's Repository and SwiftGitX's Repository
private typealias GitRepo = SwiftGitX.Repository

actor GitService {
    enum GitError: Error, LocalizedError {
        case notAGitRepository(String)
        case commandFailed(String)
        case stagingFailed(String)
        case commitFailed(String)

        var errorDescription: String? {
            switch self {
            case .notAGitRepository(let reason): return "Not a git repository: \(reason)"
            case .commandFailed(let msg): return "Git error: \(msg)"
            case .stagingFailed(let msg): return "Staging failed: \(msg)"
            case .commitFailed(let msg): return "Commit failed: \(msg)"
            }
        }
    }

    // MARK: - Public API

    /// Throws `GitError.notAGitRepository` carrying libgit2's reason (e.g. an unsupported
    /// repository extension libgit2 does not know).
    func validateRepository(at path: String) throws {
        _ = try openRepo(at: URL(fileURLWithPath: path))
    }

    /// Lists the main worktree and every linked worktree, starting from any one of them.
    ///
    /// Branch names come from libgit2 rather than the `HEAD` files on disk: in reftable repos those
    /// files only hold the placeholder `ref: refs/heads/.invalid`.
    func listWorktrees(repoPath: String) throws -> [Worktree] {
        let requested = URL(fileURLWithPath: repoPath).resolvingSymlinksInPath()
        let opened = try openRepo(at: requested)
        guard let root = try? opened.workingDirectory.resolvingSymlinksInPath() else {
            throw GitError.commandFailed("This is a bare repository. Open a working directory instead.")
        }
        guard root.path == requested.path else {
            throw GitError.commandFailed(
                "Git reports a different working directory. Open the checkout root or run git worktree repair if it moved."
            )
        }
        let commonDir = commonGitDir(for: opened)
        let openedGitDir = opened.path.resolvingSymlinksInPath()
        let openedIsMain = openedGitDir.path == commonDir.path

        func worktree(_ repo: GitRepo, at url: URL, isMain: Bool) -> Worktree {
            let name = isMain ? url.lastPathComponent : repo.path.lastPathComponent
            return Worktree(
                path: url.path,
                branch: branchName(for: repo, checkoutName: name, isMain: isMain),
                isMain: isMain,
                commitUnavailableReason: commitUnavailableReason(for: repo)
            )
        }

        // A separate gitdir can sit inside an unrelated checkout. A stale registration can
        // also point at a path that has since become a different repository.
        func verifiedRepo(at url: URL, gitDir: URL) -> GitRepo? {
            guard let repo = try? openRepo(at: url),
                  repo.path.resolvingSymlinksInPath().path == gitDir.path,
                  commonGitDir(for: repo).path == commonDir.path,
                  (try? repo.workingDirectory.resolvingSymlinksInPath().path) == url.path else { return nil }
            return repo
        }

        var worktrees = [worktree(opened, at: root, isMain: openedIsMain)]
        let mainURL = commonDir.deletingLastPathComponent()
        if !openedIsMain, let main = verifiedRepo(at: mainURL, gitDir: commonDir) {
            worktrees.insert(worktree(main, at: mainURL, isMain: true), at: 0)
        }

        let worktreesDir = commonDir.appendingPathComponent("worktrees")
        let entries = (try? FileManager.default.contentsOfDirectory(atPath: worktreesDir.path)) ?? []
        for entry in entries.sorted() {
            let registration = worktreesDir.appendingPathComponent(entry, isDirectory: true)
            guard registration.path != openedGitDir.path,
                  let gitFile = readGitPath(at: registration.appendingPathComponent("gitdir")),
                  gitFile.lastPathComponent == ".git" else { continue }
            let url = gitFile.deletingLastPathComponent()
            guard let repo = verifiedRepo(at: url, gitDir: registration) else { continue }
            worktrees.append(worktree(repo, at: url, isMain: false))
        }
        return worktrees
    }

    private func commonGitDir(for repo: GitRepo) -> URL {
        readGitPath(at: repo.path.appendingPathComponent("commondir")) ?? repo.path.resolvingSymlinksInPath()
    }

    /// Both commondir and gitdir paths are relative to the directory containing the file.
    private func readGitPath(at file: URL) -> URL? {
        guard let path = try? String(contentsOf: file, encoding: .utf8).trimmingCharacters(in: .newlines),
              !path.isEmpty else { return nil }
        return URL(fileURLWithPath: path, relativeTo: file.deletingLastPathComponent()).resolvingSymlinksInPath()
    }

    func diff(worktreePath: String) throws -> [DiffFile] {
        let url = URL(fileURLWithPath: worktreePath)
        let repo = try openRepo(at: url)

        // git diff HEAD — staged + unstaged changes vs HEAD
        let diff = try repo.diff(to: [.workingTree, .index])
        return convertDiff(diff)
    }

    func status(worktreePath: String) throws -> [(String, FileStatus)] {
        let url = URL(fileURLWithPath: worktreePath)
        let repo = try openRepo(at: url)

        return try status(in: repo)
    }

    private func status(in repo: GitRepo) throws -> [(String, FileStatus)] {
        let entries = try repo.status()
        var results: [(String, FileStatus)] = []

        for entry in entries {
            let path = entry.workingTree?.newFile.path ?? entry.index?.newFile.path ?? ""
            guard !path.isEmpty else { continue }

            let status = mapStatus(entry.status)
            results.append((path, status))
        }

        return results
    }

    /// Returns recent commits for the given worktree.
    func listCommits(worktreePath: String, limit: Int = 50) throws -> [CommitInfo] {
        let url = URL(fileURLWithPath: worktreePath)
        let repo = try openRepo(at: url)

        let commits = try repo.log(sorting: .time)
        var result: [CommitInfo] = []

        for commit in commits {
            result.append(CommitInfo(
                id: commit.id.hex,
                summary: commit.summary,
                message: commit.message,
                date: commit.date,
                authorName: commit.author.name
            ))
            if result.count >= limit { break }
        }

        return result
    }

    /// Returns the diff for a specific commit vs its parent.
    func diffCommit(worktreePath: String, commitId: String) throws -> [DiffFile] {
        let url = URL(fileURLWithPath: worktreePath)
        let repo = try openRepo(at: url)

        // Find the commit by walking the log (SwiftGitX doesn't expose lookup by OID directly)
        let commits = try repo.log(sorting: .time)
        var targetCommit: SwiftGitX.Commit?
        for commit in commits {
            if commit.id.hex == commitId {
                targetCommit = commit
                break
            }
        }

        guard let commit = targetCommit else {
            throw GitError.commandFailed("Commit \(commitId) not found")
        }

        let diff = try repo.diff(commit: commit)
        return convertDiff(diff)
    }

    // MARK: - Write Operations

    // libgit2 2.0 writes a linked reftable checkout's HEAD reflog to the main
    // checkout. Keep review available, but block writes before touching config or index.
    private func commitUnavailableReason(for repo: GitRepo) -> String? {
        let fm = FileManager.default
        guard fm.fileExists(atPath: repo.path.appendingPathComponent("commondir").path) else { return nil }

        // The worktree can have config overrides, so also check its actual ref storage.
        let message = "Use Git to commit in this linked reftable worktree. Nitpick can still review changes here."
        if fm.fileExists(atPath: repo.path.appendingPathComponent("reftable/tables.list").path) {
            return message
        }
        do {
            let storage = try repo.config.string(forKey: "extensions.refstorage")
            return storage?.lowercased() == "reftable" ? message : nil
        } catch where error.code == .notFound {
            return nil // Traditional files backend.
        } catch {
            return "Cannot verify the worktree's reference format. Use Git to commit."
        }
    }

    private func writableRepo(at path: String) throws -> GitRepo {
        let repo = try openRepo(at: URL(fileURLWithPath: path))
        if let reason = commitUnavailableReason(for: repo) {
            throw GitError.commitFailed(reason)
        }
        return repo
    }

    /// Let libgit2 locate the local config, including for relative or separate gitdirs.
    func ensureIdentity(name: String, email: String, worktreePath: String) throws {
        let repo = try writableRepo(at: worktreePath)
        do {
            try repo.config.set("user.name", to: name)
            try repo.config.set("user.email", to: email)
        } catch {
            throw GitError.commitFailed(error.message)
        }
    }

    func stageFiles(paths: [String], worktreePath: String) throws {
        guard !paths.isEmpty else { return }
        let repo = try writableRepo(at: worktreePath)
        let currentPaths = Set(try status(in: repo).map { $0.0 })
        var selected = Set(paths)
        guard selected.isSubset(of: currentPaths) else {
            throw GitError.stagingFailed("The file list changed. Refresh and review your selection.")
        }

        // SwiftGitX's single-file add bypasses ignores. Its bulk add can expand
        // filenames as patterns in libgit2 2.0. Filter the eligible changes by
        // literal path in the synchronous callback, then write the index once.
        try withRepositoryHandle(repo) { handle in
            var index: OpaquePointer?
            guard git_repository_index(&index, handle) == 0, let index else {
                throw GitError.stagingFailed("Could not open the Git index.")
            }
            defer { git_index_free(index) }

            let result = withUnsafeMutablePointer(to: &selected) { selection in
                git_index_add_all(index, nil, 0, { path, _, payload in
                    guard let path, let payload else { return -1 }
                    let paths = payload.assumingMemoryBound(to: Set<String>.self).pointee
                    return paths.contains(String(cString: path)) ? 0 : 1
                }, selection)
            }
            guard result == 0, git_index_write(index) == 0 else {
                let message = git_error_last().map { String(cString: $0.pointee.message) }
                throw GitError.stagingFailed(message ?? "Could not update the Git index.")
            }
        }
    }

    /// Create a commit with the current index (staged files).
    @discardableResult
    func commit(message: String, worktreePath: String) throws -> String {
        let repo = try writableRepo(at: worktreePath)

        do {
            let commit = try repo.commit(message: message)
            return commit.id.hex
        } catch {
            throw GitError.commitFailed(error.message)
        }
    }

    // MARK: - Helpers

    private func openRepo(at url: URL) throws -> GitRepo {
        do {
            return try GitRepo.open(at: url)
        } catch {
            let reason = error.message
            throw GitError.notAGitRepository(reason)
        }
    }

    // SwiftGitX owns libgit2's lifetime but doesn't expose its repository handle.
    private func withRepositoryHandle<T>(_ repo: GitRepo, _ body: (OpaquePointer) throws -> T) throws -> T {
        try withExtendedLifetime(repo) {
            var handle: OpaquePointer?
            guard git_repository_open(&handle, try repo.workingDirectory.path) == 0, let handle else {
                throw GitError.commandFailed("Could not open the Git working directory.")
            }
            defer { git_repository_free(handle) }
            return try body(handle)
        }
    }

    private func branchName(for repo: GitRepo, checkoutName: String, isMain: Bool) -> String {
        if repo.isHEADDetached {
            return isMain ? "\(checkoutName) (main, detached)" : "\(checkoutName) (detached)"
        }
        if let branch = try? repo.branch.current { return branch.name }

        // An unborn branch has a symbolic HEAD but no commit to resolve yet.
        return (try? withRepositoryHandle(repo) { handle in
            var head: OpaquePointer?
            guard git_reference_lookup(&head, handle, "HEAD") == 0, let head else { return checkoutName }
            defer { git_reference_free(head) }
            guard let target = git_reference_symbolic_target(head) else { return checkoutName }
            let name = String(cString: target)
            let prefix = "refs/heads/"
            return name.hasPrefix(prefix) ? String(name.dropFirst(prefix.count)) : checkoutName
        }) ?? checkoutName
    }

    private func mapStatus(_ statuses: [StatusEntry.Status]) -> FileStatus {
        // Check for untracked first (workingTreeNew without indexNew)
        if statuses.contains(.workingTreeNew) && !statuses.contains(.indexNew) {
            return .untracked
        }
        for s in statuses {
            switch s {
            case .indexNew, .workingTreeNew:
                return .added
            case .indexModified, .workingTreeModified:
                return .modified
            case .indexDeleted, .workingTreeDeleted:
                return .deleted
            case .indexRenamed, .workingTreeRenamed:
                return .renamed
            default:
                continue
            }
        }
        return .modified
    }

    // MARK: - Diff Conversion

    private func convertDiff(_ diff: SwiftGitX.Diff) -> [DiffFile] {
        var files: [DiffFile] = []

        for patch in diff.patches {
            let delta = patch.delta
            let filePath = delta.newFile.path
            let fileStatus = mapDeltaType(delta.type)
            let isBinary = delta.newFile.flags.contains(.binary) || delta.oldFile.flags.contains(.binary)

            var hunks: [DiffHunk] = []

            // Skip hunk parsing for binary files
            guard !isBinary else {
                files.append(DiffFile(path: filePath, status: fileStatus, hunks: [], isBinary: true))
                continue
            }

            for patchHunk in patch.hunks {
                var lines: [DiffLine] = []
                var oldLineNum = patchHunk.oldStart
                var newLineNum = patchHunk.newStart

                for patchLine in patchHunk.lines {
                    let lineType: DiffLineType
                    var oldNum: Int? = nil
                    var newNum: Int? = nil

                    switch patchLine.type {
                    case .context, .contextEOF:
                        lineType = .context
                        oldNum = oldLineNum
                        newNum = newLineNum
                        oldLineNum += 1
                        newLineNum += 1
                    case .addition, .additionEOF:
                        lineType = .added
                        newNum = newLineNum
                        newLineNum += 1
                    case .deletion, .deletionEOF:
                        lineType = .removed
                        oldNum = oldLineNum
                        oldLineNum += 1
                    }

                    // Strip trailing newline from content
                    var content = patchLine.content
                    if content.hasSuffix("\n") {
                        content = String(content.dropLast())
                    }

                    lines.append(DiffLine(
                        type: lineType,
                        content: content,
                        oldLineNumber: oldNum,
                        newLineNumber: newNum
                    ))
                }

                // Extract function context from hunk header
                let header = patchHunk.header.trimmingCharacters(in: .whitespacesAndNewlines)
                var headerContext = ""
                if let lastAt = header.range(of: "@@", options: .backwards,
                    range: header.index(header.startIndex, offsetBy: min(2, header.count))..<header.endIndex) {
                    headerContext = String(header[lastAt.upperBound...]).trimmingCharacters(in: .whitespaces)
                }

                hunks.append(DiffHunk(
                    oldStart: patchHunk.oldStart,
                    oldCount: patchHunk.oldLines,
                    newStart: patchHunk.newStart,
                    newCount: patchHunk.newLines,
                    header: headerContext,
                    lines: lines
                ))
            }

            files.append(DiffFile(
                path: filePath,
                status: fileStatus,
                hunks: hunks
            ))
        }

        return files
    }

    private func mapDeltaType(_ type: SwiftGitX.Diff.DeltaType) -> FileStatus {
        switch type {
        case .added: return .added
        case .deleted: return .deleted
        case .modified: return .modified
        case .renamed: return .renamed
        default: return .modified
        }
    }
}
