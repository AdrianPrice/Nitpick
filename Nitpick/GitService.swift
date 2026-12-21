import Foundation
import SwiftGitX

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
        let url = URL(fileURLWithPath: repoPath)
        _ = try openRepo(at: url)

        let fm = FileManager.default
        let commonDir = commonGitDir(forWorktreeAt: url)
        var worktrees: [Worktree] = []

        // The main worktree. When a linked worktree was opened, this may sit outside the
        // sandbox's security scope, in which case it is skipped.
        let mainURL = commonDir.deletingLastPathComponent()
        if let mainRepo = try? openRepo(at: mainURL) {
            worktrees.append(Worktree(path: mainURL.path, branch: branchName(for: mainRepo), isMain: true))
        }

        // Linked worktrees are registered under <common dir>/worktrees/<name>/gitdir.
        let worktreesDir = commonDir.appendingPathComponent("worktrees")
        let entries = ((try? fm.contentsOfDirectory(atPath: worktreesDir.path)) ?? []).sorted()
        for entry in entries {
            let gitdirFile = worktreesDir.appendingPathComponent(entry).appendingPathComponent("gitdir")
            guard let gitdirContent = try? String(contentsOf: gitdirFile, encoding: .utf8) else { continue }

            let linkedPath = gitdirContent.trimmingCharacters(in: .whitespacesAndNewlines)
            let worktreeURL = URL(fileURLWithPath: linkedPath).deletingLastPathComponent()

            // Skip worktrees that were deleted without `git worktree prune`, or that the
            // sandbox can't reach.
            guard fm.isReadableFile(atPath: worktreeURL.path),
                  let worktreeRepo = try? openRepo(at: worktreeURL) else { continue }

            worktrees.append(Worktree(
                path: worktreeURL.path,
                branch: branchName(for: worktreeRepo),
                isMain: false
            ))
        }

        // If nothing else could be listed, still show the worktree that was opened.
        if !worktrees.contains(where: { $0.path == url.path }), let repo = try? openRepo(at: url) {
            worktrees.insert(Worktree(path: url.path, branch: branchName(for: repo), isMain: false), at: 0)
        }

        return worktrees
    }

    /// The repository's shared git directory (the main worktree's `.git`), found from any worktree.
    private func commonGitDir(forWorktreeAt url: URL) -> URL {
        let dotGit = url.appendingPathComponent(".git")
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: dotGit.path, isDirectory: &isDir),
              !isDir.boolValue,
              let content = try? String(contentsOf: dotGit, encoding: .utf8) else {
            return dotGit
        }

        // Linked worktree: `.git` is a file containing "gitdir: <main>/.git/worktrees/<name>",
        // and that directory's `commondir` file points back at the shared git directory.
        let gitdirPath = content.trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "gitdir: ", with: "")
        let worktreeGitDir = URL(fileURLWithPath: gitdirPath, relativeTo: url).standardizedFileURL
        guard let commondir = try? String(
            contentsOf: worktreeGitDir.appendingPathComponent("commondir"), encoding: .utf8
        ) else {
            return worktreeGitDir
        }
        let commondirPath = commondir.trimmingCharacters(in: .whitespacesAndNewlines)
        return URL(fileURLWithPath: commondirPath, relativeTo: worktreeGitDir.appendingPathComponent(""))
            .standardizedFileURL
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

    /// Ensures the repo-local git config has user.name and user.email set.
    /// This is needed because the App Sandbox prevents libgit2 from reading ~/.gitconfig.
    func ensureIdentity(name: String, email: String, worktreePath: String) throws {
        let url = URL(fileURLWithPath: worktreePath)

        // Find the .git directory (could be a file for worktrees pointing elsewhere)
        let gitPath = url.appendingPathComponent(".git")
        let configURL: URL

        let fm = FileManager.default
        var isDir: ObjCBool = false
        if fm.fileExists(atPath: gitPath.path, isDirectory: &isDir), isDir.boolValue {
            configURL = gitPath.appendingPathComponent("config")
        } else if fm.fileExists(atPath: gitPath.path) {
            // .git is a file (worktree) — read the actual gitdir path
            guard let content = try? String(contentsOf: gitPath, encoding: .utf8),
                  content.hasPrefix("gitdir: ") else {
                throw GitError.commandFailed("Cannot locate git config for worktree")
            }
            let gitdirPath = content.trimmingCharacters(in: .whitespacesAndNewlines)
                .replacingOccurrences(of: "gitdir: ", with: "")
            // For worktrees, write to the shared repo config (parent)
            let gitdirURL = URL(fileURLWithPath: gitdirPath, relativeTo: url)
            // Go up from .git/worktrees/<name> to .git/config
            let repoGitDir = gitdirURL.deletingLastPathComponent().deletingLastPathComponent()
            configURL = repoGitDir.appendingPathComponent("config")
        } else {
            throw GitError.commandFailed("No .git directory found")
        }

        // Read existing config
        var config = (try? String(contentsOf: configURL, encoding: .utf8)) ?? ""

        // Check if [user] section already has the values we need
        if config.contains("name = \(name)") && config.contains("email = \(email)") {
            return // Already configured
        }

        // Remove existing [user] section if present (we'll rewrite it)
        if let userRange = config.range(of: #"\[user\][^\[]*"#, options: .regularExpression) {
            config.removeSubrange(userRange)
        }

        // Append [user] section
        let userSection = "\n[user]\n\tname = \(name)\n\temail = \(email)\n"
        config.append(userSection)

        try config.write(to: configURL, atomically: true, encoding: .utf8)
    }

    /// Stage specific files by their relative paths (one at a time for reliability).
    func stageFiles(paths: [String], worktreePath: String) throws {
        let url = URL(fileURLWithPath: worktreePath)
        let repo = try openRepo(at: url)

        for path in paths {
            do {
                try repo.add(path: path)
            } catch {
                throw GitError.stagingFailed("\(path): \(error.message)")
            }
        }
    }

    /// Create a commit with the current index (staged files).
    @discardableResult
    func commit(message: String, worktreePath: String) throws -> String {
        let url = URL(fileURLWithPath: worktreePath)
        let repo = try openRepo(at: url)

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

    private func branchName(for repo: GitRepo) -> String {
        do {
            let branch = try repo.branch.current
            return branch.name
        } catch {
            return "(detached)"
        }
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
