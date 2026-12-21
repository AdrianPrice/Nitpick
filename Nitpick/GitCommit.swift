import CryptoKit
import Foundation
import SwiftGitX
import libgit2

extension GitService {
    /// Read-only. Also used immediately before preparing the proposed commit.
    /// This is deliberately stricter than the diff viewer. Unsupported Git
    /// states remain reviewable and can be committed with Git itself.
    func commitSnapshot(worktreePath: String) throws -> CommitSnapshot {
        let repo = try writableRepo(at: worktreePath)
        let root = URL(fileURLWithPath: worktreePath).resolvingSymlinksInPath()
        guard try repo.workingDirectory.resolvingSymlinksInPath().path == root.path else {
            throw GitError.commitFailed("The checkout moved. Reopen the repository.")
        }
        return try withRepositoryHandle(repo) { handle in
            var index: OpaquePointer?
            guard git_repository_index(&index, handle) == 0, let index else {
                throw GitError.commitFailed("Cannot read the Git index.")
            }
            defer { git_index_free(index) }
            guard git_index_has_conflicts(index) == 0 else {
                throw GitError.commitFailed("Unresolved conflicts. Resolve them with Git before committing.")
            }
            guard git_repository_state(handle) == GIT_REPOSITORY_STATE_NONE.rawValue else {
                throw GitError.commitFailed("Finish the current Git operation before committing.")
            }
            let entries = try repo.status()
            guard !entries.contains(where: { $0.index != nil }) else {
                throw GitError.commitFailed("This checkout has staged changes. Commit or unstage them with Git first.")
            }
            var head: OpaquePointer?
            guard git_reference_lookup(&head, handle, "HEAD") == 0, let head else {
                throw GitError.commitFailed("Cannot verify HEAD.")
            }
            defer { git_reference_free(head) }
            guard let target = git_reference_symbolic_target(head),
                  String(cString: target).hasPrefix("refs/heads/") else {
                throw GitError.commitFailed("HEAD is detached. Use Git to commit or check out a branch.")
            }
            // An alias under refs/heads can redirect a write to a different branch.
            // Only a direct branch or a genuinely missing first branch is writable.
            let branchRef = String(cString: target)
            var branch: OpaquePointer?
            let lookup = git_reference_lookup(&branch, handle, target)
            defer { git_reference_free(branch) }
            let parent: String?
            if lookup == GIT_ENOTFOUND.rawValue && git_repository_head_unborn(handle) == 1 {
                parent = nil
            } else {
                guard lookup == 0, let branch, git_reference_type(branch) == GIT_REFERENCE_DIRECT,
                      let id = git_reference_target(branch) else {
                    throw GitError.commitFailed("Cannot verify a direct branch. Use Git to commit on a symbolic branch.")
                }
                parent = String(cString: git_oid_tostr_s(id))
            }
            guard let indexPath = git_index_path(index) else {
                throw GitError.commitFailed("Cannot locate the Git index.")
            }
            let indexURL = URL(fileURLWithPath: String(cString: indexPath))
            let digest: Data?
            if FileManager.default.fileExists(atPath: indexURL.path) {
                digest = Data(SHA256.hash(data: try Data(contentsOf: indexURL, options: .mappedIfSafe)))
            } else {
                digest = nil
            }

            var changes = [String: CommitSnapshot.Change]()
            for entry in entries {
                guard let path = entry.workingTree?.newFile.path, !path.isEmpty, changes[path] == nil else {
                    throw GitError.commitFailed("Cannot identify all changed paths. Use Git to commit.")
                }
                if entry.status.contains(.workingTreeDeleted) {
                    changes[path] = .deletion
                    continue
                }
                var info = stat()
                let absolute = root.appendingPathComponent(path).path
                guard lstat(absolute, &info) == 0, (info.st_mode & S_IFMT) == S_IFREG else {
                    throw GitError.commitFailed("Use Git to commit links, submodules or special files (\(path)).")
                }
                if entry.status.contains(.workingTreeNew), info.st_size > 1_048_576 {
                    throw GitError.commitFailed("Untracked file over 1 MiB (\(path)). Use Git to commit or ignore it.")
                }
                var blob = git_oid()
                guard git_repository_hashfile(&blob, handle, path, GIT_OBJECT_BLOB, nil) == 0 else {
                    throw GitError.commitFailed("Cannot verify \(path). Refresh and review it again.")
                }
                changes[path] = .file(blob: String(cString: git_oid_tostr_s(&blob)), mode: UInt32(info.st_mode),
                                      inode: info.st_ino, seconds: info.st_ctimespec.tv_sec,
                                      nanos: info.st_ctimespec.tv_nsec)
            }
            let name = String(branchRef.dropFirst("refs/heads/".count))
            let identity = try ReviewIdentity(checkout: root.path, branch: name, gitDirectory: repo.path)
            return CommitSnapshot(worktreePath: root.path, gitDirectory: repo.path.resolvingSymlinksInPath().path,
                                  reviewIdentity: identity, branchRef: branchRef, parent: parent,
                                  indexDigest: digest, changes: changes)
        }
    }

    /// Diff loading can span several filesystem reads. Detect even an edit
    /// followed by an atomic restore of the original bytes during that time.
    func validateDisplayedCommit(_ snapshot: CommitSnapshot) throws {
        guard try commitSnapshot(worktreePath: snapshot.worktreePath) == snapshot else {
            throw GitError.commitFailed("The checkout changed while loading. Refresh before committing.")
        }
    }

    /// One actor turn, no suspension points. Never stage into the real on-disk
    /// index. A failed validation or ref update only discards the private copy.
    @discardableResult
    func commit(_ expected: CommitSnapshot, paths: Set<String>, message: String, identity: CommitIdentity) throws -> String {
        let stale = GitError.commitFailed("The checkout changed. Refresh and review your selection again.")
        guard identity.isValid else { throw GitError.commitFailed("Check your Git name and email in Settings.") }
        guard !message.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, !message.contains("\0") else {
            throw GitError.commitFailed("Enter a commit message.")
        }
        guard !paths.isEmpty, paths.isSubset(of: expected.changes.keys),
              try commitSnapshot(worktreePath: expected.worktreePath) == expected else { throw stale }

        let repo = try writableRepo(at: expected.worktreePath)
        return try withRepositoryHandle(repo) { handle in
            var signature: UnsafeMutablePointer<git_signature>?
            guard git_signature_now(&signature, identity.name, identity.email) == 0, let signature else {
                throw GitError.commitFailed("Invalid Git identity. Check Settings.")
            }
            defer { git_signature_free(signature) }

            let index = URL(fileURLWithPath: expected.gitDirectory).appendingPathComponent("index")
            let lock = index.appendingPathExtension("lock")
            let fd = open(lock.path, O_WRONLY | O_CREAT | O_EXCL, 0o666)
            guard fd >= 0 else {
                throw GitError.commitFailed("Cannot lock the Git index. Check for another Git operation and retry.")
            }
            close(fd)
            defer { try? FileManager.default.removeItem(at: lock) }
            guard try commitSnapshot(worktreePath: expected.worktreePath) == expected else { throw stale }

            let temp = index.deletingLastPathComponent().appendingPathComponent("nitpick-index-\(UUID().uuidString)")
            defer { try? FileManager.default.removeItem(at: temp) }
            if expected.indexDigest != nil { try FileManager.default.copyItem(at: index, to: temp) }
            let tree = try prepareTree(repo: handle, snapshot: expected, paths: paths, destination: temp)
            defer { git_tree_free(tree) }
            guard try commitSnapshot(worktreePath: expected.worktreePath) == expected else { throw stale }

            var parent: OpaquePointer?
            if let previousID = expected.parent {
                guard git_revparse_single(&parent, handle, previousID) == 0 else { throw stale }
            }
            defer { git_object_free(parent) }
            var id = git_oid()
            if parent == nil {
                // Write the object first, leaving a concurrently created branch alone.
                guard git_commit_create(&id, handle, nil, signature, signature, nil, message, tree, 0, nil) == 0 else {
                    throw GitError.commitFailed("Cannot create the initial commit.")
                }
                try createInitialBranch(handle, name: expected.branchRef, commit: &id, identity: identity)
            } else if git_commit_create(&id, handle, expected.branchRef, signature, signature,
                                        nil, message, tree, 1, &parent) != 0 {
                // libgit2 checks that the branch still points to the supplied parent.
                throw GitError.commitFailed("Cannot update the branch. Check Git status and refresh.")
            }
            let result = String(cString: git_oid_tostr_s(&id))
            guard rename(temp.path, index.path) == 0 else {
                throw GitError.commitFailed("Created \(result), but the index could not be updated. Check git status before retrying.")
            }
            return result
        }
    }

    func createInitialBranch(_ repo: OpaquePointer, name: String, commit: inout git_oid, identity: CommitIdentity) throws {
        // An all-zero expected ID requires the branch to still be absent under
        // the ref lock. The reflog identity is local to this repository handle.
        var missing = git_oid()
        missing.type = commit.type
        var created: OpaquePointer?
        defer { git_reference_free(created) }
        guard git_repository_set_ident(repo, identity.name, identity.email) == 0,
              git_reference_create_matching(&created, repo, name, &commit, 0, &missing, "commit (initial)") == 0 else {
            throw GitError.commitFailed("Cannot create the branch. Check Git status and refresh.")
        }
    }

    /// Let libgit2 apply its normal file filters and mode rules in memory,
    /// then transfer only the validated entries to a separate index file.
    private func prepareTree(repo: OpaquePointer, snapshot: CommitSnapshot, paths: Set<String>, destination: URL) throws -> OpaquePointer {
        var source: OpaquePointer?
        guard git_repository_index(&source, repo) == 0, let source else {
            throw GitError.stagingFailed("Cannot read the index.")
        }
        defer { git_index_free(source) }
        var options = git_index_options()
        var prepared: OpaquePointer?
        guard git_index_options_init(&options, UInt32(GIT_INDEX_OPTIONS_VERSION)) == 0 else {
            throw GitError.stagingFailed("Cannot initialize Git index options.")
        }
        options.oid_type = git_repository_oid_type(repo)
        guard git_index_open_ext(&prepared, destination.path, &options) == 0, let prepared else {
            throw GitError.stagingFailed("Cannot prepare a separate index.")
        }
        defer { git_index_free(prepared) }
        for path in paths.sorted() {
            let changed = GitError.stagingFailed("\(path) changed. Refresh and review your selection again.")
            switch snapshot.changes[path] {
            case .deletion:
                guard git_index_remove_bypath(prepared, path) == 0 else { throw changed }
            case let .file(blob, mode, _, _, _):
                // core.filemode=false preserves the existing index mode.
                let expectedMode: UInt32
                if git_index_caps(source) & Int32(GIT_INDEX_CAPABILITY_NO_FILEMODE.rawValue) != 0 {
                    expectedMode = git_index_get_bypath(source, path, 0)?.pointee.mode ?? 0o100644
                } else {
                    expectedMode = mode & 0o100 != 0 ? 0o100755 : 0o100644
                }
                guard git_index_add_bypath(source, path) == 0,
                      let entry = git_index_get_bypath(source, path, 0) else { throw changed }
                var oid = entry.pointee.id
                guard entry.pointee.mode == expectedMode,
                      String(cString: git_oid_tostr_s(&oid)) == blob,
                      git_index_add(prepared, entry) == 0 else { throw changed }
            case nil: throw changed
            }
        }

        // Catch implicit path changes too, e.g. file/directory replacements.
        var oldTree: OpaquePointer?
        if let parent = snapshot.parent {
            guard git_revparse_single(&oldTree, repo, "\(parent)^{tree}") == 0 else {
                throw GitError.stagingFailed("Cannot verify the previous tree.")
            }
        }
        defer { git_object_free(oldTree) }
        var diff: OpaquePointer?
        guard git_diff_tree_to_index(&diff, repo, oldTree, prepared, nil) == 0, let diff else {
            throw GitError.stagingFailed("Cannot verify the selected changes.")
        }
        defer { git_diff_free(diff) }
        let actual = (0..<git_diff_num_deltas(diff)).compactMap { deltaIndex in
            git_diff_get_delta(diff, deltaIndex).map { String(cString: $0.pointee.new_file.path) }
        }
        guard actual.count == paths.count, Set(actual) == paths else {
            throw GitError.stagingFailed("The proposed commit differs from your selection. Use Git to commit.")
        }
        var id = git_oid()
        var tree: OpaquePointer?
        guard git_index_write_tree_to(&id, prepared, repo) == 0, git_index_write(prepared) == 0,
              git_tree_lookup(&tree, repo, &id) == 0, let tree else {
            throw GitError.stagingFailed("Cannot prepare the selected changes.")
        }
        return tree
    }
}
