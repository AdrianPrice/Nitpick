import Foundation
import Testing
@testable import Nitpick

@MainActor
struct BranchComparisonTests {
    @Test func comparesCommittedFeatureWorkFromMergeBase() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let git = GitService()
        func write(_ text: String, to path: String) throws {
            let file = dir.appendingPathComponent(path)
            try FileManager.default.createDirectory(at: file.deletingLastPathComponent(),
                                                    withIntermediateDirectories: true)
            try text.write(to: file, atomically: true, encoding: .utf8)
        }
        try write("ref: refs/heads/main\n", to: ".git/HEAD")
        try write("[core]\n  bare = false\n", to: ".git/config")
        try write("!*\n", to: ".git/info/exclude")
        for folder in [".git/refs/heads", ".git/objects"] {
            try FileManager.default.createDirectory(at: dir.appendingPathComponent(folder),
                                                    withIntermediateDirectories: true)
        }
        try await git.ensureIdentity(name: "Example", email: "a@example.invalid", worktreePath: dir.path)
        func commit(_ text: String) async throws -> String {
            try write(text + "\n", to: "file")
            try await git.stageFiles(paths: ["file"], worktreePath: dir.path)
            return try await git.commit(message: text, worktreePath: dir.path)
        }
        let base = try await commit("base")
        let feature = try await commit("feature")
        try write(feature + "\n", to: ".git/refs/heads/feature")
        try write(base + "\n", to: ".git/refs/heads/main")
        // Restore the base index before creating the independent main change.
        try write("base\n", to: "file")
        try await git.stageFiles(paths: ["file"], worktreePath: dir.path)
        _ = try await commit("main only")
        try write("ref: refs/heads/feature\n", to: ".git/HEAD")
        try write("unsaved\n", to: "file")
        let options = try await git.comparisonBranches(at: dir.path)
        #expect(options == ["refs/heads/main"])
        let range = try await git.comparison(at: dir.path, against: "refs/heads/main")
        #expect(range.mergeBaseID == base)
        #expect(range.headID == feature)
        let diff = try await git.diffComparison(at: dir.path, range: range)
        #expect(diff.flatMap(\.allLines).map(\.content) == ["base", "feature"])
        let target = DiffTarget.comparison(range)
        #expect(!target.isWorkingTree)
        let data = try JSONEncoder().encode(target)
        #expect(try JSONDecoder().decode(DiffTarget.self, from: data) == target)
        await #expect(throws: GitService.GitError.self) {
            try await git.comparison(at: dir.path, against: "refs/heads/deleted")
        }
    }
}
