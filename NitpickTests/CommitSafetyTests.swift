import Foundation
import Testing
import SwiftGitX
import libgit2
@testable import Nitpick

@MainActor
struct CommitSafetyTests {
    private let git = GitService()
    private let root = FileManager.default.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent(UUID().uuidString)
    private let identity = CommitIdentity(name: "Review Author", email: "review@example.invalid")

    private func put(_ text: String, _ path: String) throws {
        let url = root.appendingPathComponent(path)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try text.write(to: url, atomically: true, encoding: .utf8)
    }

    @discardableResult
    private func seed(_ text: String? = "base\n") async throws -> String {
        for dir in ["objects", "refs/heads"] {
            try FileManager.default.createDirectory(at: root.appendingPathComponent(".git/\(dir)"), withIntermediateDirectories: true)
        }
        try put("ref: refs/heads/main\n", ".git/HEAD")
        try put("[core]\n\trepositoryformatversion = 0\n\tbare = false\n\tfilemode = true\n", ".git/config")
        try put("!*\n", ".git/info/exclude")
        try await git.ensureIdentity(name: "Repository Author", email: "repo@example.invalid", worktreePath: root.path)
        guard let text else {
            let repo = try SwiftGitX.Repository.open(at: root)
            return try repo.commit(message: "Empty root", options: .allowEmpty).id.hex
        }
        try put(text, "A.txt")
        try await git.stageFiles(paths: ["A.txt"], worktreePath: root.path)
        return try await git.commit(message: "Base", worktreePath: root.path)
    }

    private func protectedFiles() throws -> [Data] {
        try [".git/HEAD", ".git/refs/heads/main", ".git/index", ".git/config"].map {
            try Data(contentsOf: root.appendingPathComponent($0))
        }
    }

    @Test func restoredBytesCannotReenableStaleConfirmation() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        try await seed()
        try put("original\n", "A.txt")
        let plan = try await git.commitSnapshot(worktreePath: root.path)
        let state = AppState()
        state.selectedWorktree = Worktree(path: root.path, branch: "main", isMain: true)
        await state.refreshDiff()
        state.openCommitSheet()
        try #require(state.showCommitSheet)
        try put("other\n", "A.txt")
        await state.refreshDiff()
        try put("original\n", "A.txt")
        await #expect(throws: GitService.GitError.self) {
            try await git.validateDisplayedCommit(plan)
        }
        await state.refreshDiff()
        #expect(state.commitUnavailableReason != nil)
    }

    @Test(arguments: [false, true])
    func existingStagingBlocksCommit(partial: Bool) async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        try await seed()
        try put("externally staged\n", "A.txt")
        try put("intended\n", "B.txt")
        let plan = try await git.commitSnapshot(worktreePath: root.path)
        try await git.stageFiles(paths: ["A.txt"], worktreePath: root.path)
        if partial { try put("other local work\n", "A.txt") }
        let before = try protectedFiles()
        let state = AppState()
        state.selectedWorktree = Worktree(path: root.path, branch: "main", isMain: true)
        await state.refreshDiff()
        state.openCommitSheet()
        #expect(state.commitUnavailableReason?.contains("staged") == true)
        #expect(!state.showCommitSheet)
        await #expect(throws: GitService.GitError.self) {
            try await git.commit(plan, paths: ["B.txt"], message: "B only", identity: identity)
        }
        #expect(try protectedFiles() == before)
    }

    @Test(arguments: ["rewrite", "delete", "mode", "branch", "head", "operation", "lock", "ref-lock"])
    func staleOrBusyCheckoutRemainsUntouched(_ change: String) async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let id = try await seed()
        try put("reviewed\n", "A.txt")
        let plan = try await git.commitSnapshot(worktreePath: root.path)
        let file = root.appendingPathComponent("A.txt")
        switch change {
        case "rewrite": try put("unseen!!\n", "A.txt")
        case "delete": try FileManager.default.removeItem(at: file)
        case "mode": try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: file.path)
        case "branch":
            try put(id + "\n", ".git/refs/heads/other")
            try put("ref: refs/heads/other\n", ".git/HEAD")
        case "head":
            try put("external\n", "B.txt")
            try await git.stageFiles(paths: ["B.txt"], worktreePath: root.path)
            try await git.commit(message: "External", worktreePath: root.path)
        case "operation": try put(id + "\n", ".git/CHERRY_PICK_HEAD")
        case "lock": try put("external lock", ".git/index.lock")
        case "ref-lock": try put("external lock", ".git/refs/heads/main.lock")
        default: Issue.record("Missing fixture")
        }
        let before = try protectedFiles()
        let working = try? Data(contentsOf: file)
        await #expect(throws: GitService.GitError.self) {
            try await git.commit(plan, paths: ["A.txt"], message: "Review", identity: identity)
        }
        #expect(try protectedFiles() == before)
        #expect((try? Data(contentsOf: file)) == working)
        let lock = try? String(contentsOf: root.appendingPathComponent(".git/index.lock"), encoding: .utf8)
        #expect(lock == (change == "lock" ? "external lock" : nil))
    }

    @Test func sheetKeepsDraftAndInvalidatesSelectionAfterRefresh() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        try await seed()
        try put("reviewed\n", "A.txt")
        let state = AppState()
        state.selectedWorktree = Worktree(path: root.path, branch: "main", isMain: true)
        await state.refreshDiff()
        state.commitMessage = "Keep this draft"
        state.openCommitSheet()
        try #require(state.showCommitSheet)
        #expect(state.selectedFilesForCommit.isEmpty)
        #expect(state.commitMessage == "Keep this draft")
        state.selectedFilesForCommit = ["A.txt"]
        try put("agent edit\n", "A.txt")
        await state.refreshDiff()
        #expect(state.commitUnavailableReason != nil)
        state.showCommitSheet = false
        state.openCommitSheet()
        #expect(state.commitUnavailableReason == nil)
        #expect(state.commitMessage == "Keep this draft")
        #expect(state.selectedFilesForCommit.isEmpty)
    }

    @Test func selectedChangesUseTemporaryIdentityAndLeaveOtherFilesAlone() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        try await seed()
        let config = root.appendingPathComponent(".git/config")
        let before = try Data(contentsOf: config)
        try FileManager.default.removeItem(at: root.appendingPathComponent("A.txt"))
        try put("selected\n", "B.txt")
        try put("not selected\n", "C.txt")
        let plan = try await git.commitSnapshot(worktreePath: root.path)
        let id = try await git.commit(plan, paths: ["A.txt", "B.txt"], message: "Review", identity: identity)
        let changes = try await git.diffCommit(worktreePath: root.path, commitId: id)
        #expect(changes.map(\.path).sorted() == ["A.txt", "B.txt"])
        let status = try await git.status(worktreePath: root.path)
        #expect(status.map { $0.0 } == ["C.txt"])
        let history = try await git.listCommits(worktreePath: root.path)
        #expect(history.first(where: { $0.id == id })?.authorName == identity.name)
        #expect(try Data(contentsOf: config) == before)
    }

    @Test func emptyRootCommitIsEmpty() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let id = try await seed(nil)
        let files = try await git.diffCommit(worktreePath: root.path, commitId: id)
        #expect(files.isEmpty)
    }

    @Test(arguments: [true, false], [true, false])
    func eofMarkersAreMetadata(oldLF: Bool, newLF: Bool) async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let id = try await seed(oldLF ? "old\n" : "old")
        let initial = try await git.diffCommit(worktreePath: root.path, commitId: id)
        #expect(initial.map(\.path) == ["A.txt"])
        #expect(initial.first?.allLines.map(\.content) == ["old"])
        #expect((initial.first?.hunks.first?.eofNote != nil) == !oldLF)
        try put(newLF ? "new\n" : "new", "A.txt")
        let files = try await git.diff(worktreePath: root.path)
        let file = try #require(files.first)
        #expect(file.allLines.map(\.content) == ["old", "new"])
        #expect(file.allLines.compactMap(\.oldLineNumber) == [1])
        #expect(file.allLines.compactMap(\.newLineNumber) == [1])
        #expect(file.addedCount == 1 && file.removedCount == 1)
        #expect((file.hunks.first?.eofNote != nil) == (!oldLF || !newLF))
    }
}

extension CommitSafetyTests {
    @Test func largeUntrackedFileByItselfDoesNotEnterCommitPreparation() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        try await seed()
        try put(String(repeating: "x", count: 1_048_577), "large.txt")
        let state = AppState(reviewDirectory: root.appending(path: ".git/test-reviews"))
        try #require(await state.openRepository(at: root))
        #expect(state.commitUnavailableReason?.contains("over 1 MiB") == true)
        #expect(state.diffFiles.first?.previewUnavailableReason != nil)
        #expect(state.diffFiles.first?.hunks.isEmpty == true)
    }

    @Test func symbolicBranchIsReviewOnly() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        try await seed()
        try put("work\n", "A.txt")
        try put("ref: refs/heads/main\n", ".git/refs/heads/alias")
        try put("ref: refs/heads/alias\n", ".git/HEAD")
        let before = try protectedFiles()
        let state = AppState(reviewDirectory: root.appending(path: ".git/test-reviews"))
        try #require(await state.openRepository(at: root))
        #expect(state.diffFiles.map(\.path) == ["A.txt"])
        #expect(state.commitUnavailableReason?.contains("symbolic branch") == true)
        state.openCommitSheet()
        #expect(!state.showCommitSheet)
        #expect(try protectedFiles() == before)
    }
}

private extension GitService {
    func tryInstallingInitialBranch(at root: URL, commit: String, author: CommitIdentity) throws {
        try withRepositoryHandle(SwiftGitX.Repository.open(at: root)) { handle in
            var objectID = git_oid()
            try #require(git_oid_from_string(&objectID, commit, git_repository_oid_type(handle)) == 0)
            try createInitialBranch(handle, name: "refs/heads/main", commit: &objectID, identity: author)
        }
    }
}

extension CommitSafetyTests {
    @Test func initialBranchCreationCannotOverwriteAnotherWriter() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let candidate = try await seed()
        try put("external commit\n", "A.txt")
        try await git.stageFiles(paths: ["A.txt"], worktreePath: root.path)
        _ = try await git.commit(message: "Other writer", worktreePath: root.path)
        let before = try protectedFiles()
        await #expect(throws: GitService.GitError.self) {
            try await git.tryInstallingInitialBranch(at: root, commit: candidate, author: identity)
        }
        #expect(try protectedFiles() == before)
    }
}
