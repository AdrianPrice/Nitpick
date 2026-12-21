import Foundation
import Testing
@testable import Nitpick

struct CommitSelectionTests {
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
        try await service.stageFiles(paths: [selected], worktreePath: repo.path)
        let id = try await service.commit(message: "Only the selected file", worktreePath: repo.path)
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
        try #require(state.selectedFilesForCommit == Set(["main.swift", ".env"]))

        try ignoreEnvironmentFile(in: repo)
        await state.refreshDiff()
        try #require(state.errorMessage == nil)
        #expect(state.diffFiles.map(\.path) == ["main.swift"])
        #expect(state.selectedFilesForCommit == Set(["main.swift"]))

        try await service.stageFiles(paths: Array(state.selectedFilesForCommit), worktreePath: repo.path)
        let id = try await service.commit(message: "Update main", worktreePath: repo.path)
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

        // The rules can change after the last refresh. Put the valid path first to catch partial staging.
        try ignoreEnvironmentFile(in: repo)
        await #expect(throws: GitService.GitError.self) {
            try await service.stageFiles(paths: paths, worktreePath: repo.path)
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
        try await service.ensureIdentity(name: "Fixture", email: "fixture@example.invalid", worktreePath: repo.path)
        let source = repo.appendingPathComponent("main.swift")
        try "first\n".write(to: source, atomically: true, encoding: .utf8)
        try await service.stageFiles(paths: ["main.swift"], worktreePath: repo.path)
        try await service.commit(message: "Initial commit", worktreePath: repo.path)
        try "second\n".write(to: source, atomically: true, encoding: .utf8)
        try "fixture\n".write(to: repo.appendingPathComponent(".env"), atomically: true, encoding: .utf8)
        return service
    }

    private func ignoreEnvironmentFile(in repo: URL) throws {
        try "!main.swift\n.env\n".write(to: repo.appendingPathComponent(".git/info/exclude"), atomically: true, encoding: .utf8)
    }
}
