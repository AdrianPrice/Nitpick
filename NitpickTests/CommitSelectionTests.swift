import Foundation
import Testing
@testable import Nitpick

struct CommitSelectionTests {
    let identity = CommitIdentity(name: "Fixture", email: "fixture@example.invalid")

    @MainActor
    @Test(arguments: ["route-[id].swift", "#scratch", "*.swift"])
    func stagingMatchesOnlyTheSelectedFilename(_ selected: String) async throws {
        let repo = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: repo) }
        let service = try await prepareRepository(at: repo)
        try "!*\n".write(to: repo.appendingPathComponent(".git/info/exclude"), atomically: true, encoding: .utf8)
        for name in [selected, "route-i.swift"] {
            try "fixture\n".write(to: repo.appendingPathComponent(name), atomically: true, encoding: .utf8)
        }
        let plan = try await service.commitSnapshot(worktreePath: repo.path)
        let id = try await service.commit(plan, paths: [selected], message: "Only the selected file", identity: identity)
        let changes = try await service.diffCommit(worktreePath: repo.path, commitId: id)
        #expect(changes.map(\.path) == [selected])
    }

    @MainActor
    @Test func refreshDropsNewlyIgnoredFilesFromOpenCommitSheet() async throws {
        let repo = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: repo) }
        let service = try await prepareRepository(at: repo)
        let state = AppState()
        state.selectedWorktree = Worktree(path: repo.path, branch: "main", isMain: true)
        await state.refreshDiff()
        try #require(state.errorMessage == nil)
        state.openCommitSheet()
        try #require(state.showCommitSheet && state.selectedFilesForCommit.isEmpty)
        state.selectedFilesForCommit = ["main.swift", ".env"]

        try ignoreEnvironmentFile(in: repo)
        await state.refreshDiff()
        try #require(state.errorMessage == nil)
        #expect(state.diffFiles.map(\.path) == ["main.swift"])
        #expect(state.selectedFilesForCommit == Set(["main.swift"]))

        #expect(state.commitUnavailableReason != nil)
        let plan = try await service.commitSnapshot(worktreePath: repo.path)
        let id = try await service.commit(plan, paths: state.selectedFilesForCommit, message: "Update main", identity: identity)
        let changes = try await service.diffCommit(worktreePath: repo.path, commitId: id)
        #expect(changes.map(\.path) == ["main.swift"])
    }

    @Test func stagingRejectsStaleSelectionBeforeChangingIndex() async throws {
        let repo = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: repo) }
        let service = try await prepareRepository(at: repo)
        let paths = ["main.swift", ".env"]
        let status = try await service.status(worktreePath: repo.path)
        try #require(Set(status.map { $0.0 }) == Set(paths))
        let index = repo.appendingPathComponent(".git/index")
        let original = try Data(contentsOf: index)

        let plan = try await service.commitSnapshot(worktreePath: repo.path)
        // The rules can change after the last refresh.
        try ignoreEnvironmentFile(in: repo)
        await #expect(throws: GitService.GitError.self) {
            try await service.commit(plan, paths: Set(paths), message: "Stale selection", identity: identity)
        }
        let updated = try Data(contentsOf: index)
        #expect(updated == original)
    }

    private func prepareRepository(at repo: URL) async throws -> GitService {
        let git = repo.appendingPathComponent(".git")
        for path in ["objects", "refs/heads", "info"] {
            try FileManager.default.createDirectory(at: git.appendingPathComponent(path), withIntermediateDirectories: true)
        }
        try "ref: refs/heads/main\n".write(to: git.appendingPathComponent("HEAD"), atomically: true, encoding: .utf8)
        try "[core]\n\trepositoryformatversion = 0\n\tbare = false\n".write(
            to: git.appendingPathComponent("config"), atomically: true, encoding: .utf8
        )
        // Override any global ignore patterns for these two fixture files.
        try "!main.swift\n!.env\n".write(to: git.appendingPathComponent("info/exclude"), atomically: true, encoding: .utf8)
        let service = GitService()
        let source = repo.appendingPathComponent("main.swift")
        try "first\n".write(to: source, atomically: true, encoding: .utf8)
        let plan = try await service.commitSnapshot(worktreePath: repo.path)
        try await service.commit(plan, paths: ["main.swift"], message: "Initial commit", identity: identity)
        try "second\n".write(to: source, atomically: true, encoding: .utf8)
        try "fixture\n".write(to: repo.appendingPathComponent(".env"), atomically: true, encoding: .utf8)
        return service
    }

    private func ignoreEnvironmentFile(in repo: URL) throws {
        try "!main.swift\n.env\n".write(to: repo.appendingPathComponent(".git/info/exclude"), atomically: true, encoding: .utf8)
    }
}
