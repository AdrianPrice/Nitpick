import Foundation
import Testing
@testable import Nitpick

@MainActor
struct WorktreeTests {
    private let root = FileManager.default.temporaryDirectory.resolvingSymlinksInPath()
        .appendingPathComponent(UUID().uuidString)

    @Test func relativeLinksWorkFromEveryCheckoutAndDetachedLabelsAreDistinct() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let main = root.appendingPathComponent("main")
        let git = main.appendingPathComponent(".git")
        try makeGitDir(git)
        let service = GitService()
        try await service.ensureIdentity(name: "Fixture", email: "test@example.invalid", worktreePath: main.path)
        try Self.write("!fixture.txt\n", to: git.appendingPathComponent("info/exclude"))
        try Self.write("fixture\n", to: main.appendingPathComponent("fixture.txt"))
        try await service.stageFiles(paths: ["fixture.txt"], worktreePath: main.path)
        let commit = try await service.commit(message: "Initial commit", worktreePath: main.path)

        let first = root.appendingPathComponent("first")
        let second = root.appendingPathComponent("second")
        try Self.addLinked("first", to: git, at: first, head: commit, relative: true)
        try Self.addLinked("second", to: git, at: second, head: commit, relative: true)
        let alias = root.appendingPathComponent("alias")
        try FileManager.default.createSymbolicLink(at: alias, withDestinationURL: first)

        for checkout in [main, first, second, alias] {
            let trees = try await service.listWorktrees(repoPath: checkout.path)
            #expect(trees.filter(\.isMain).map(\.path) == [main.path])
            #expect(trees.map(\.path).sorted() == [main.path, first.path, second.path].sorted())
            #expect(Set(trees.map(\.displayName)) == Set(["main", "first (detached)", "second (detached)"]))
            #expect(trees.allSatisfy { $0.commitUnavailableReason == nil })
        }

        try Self.write("\(commit)\n", to: git.appendingPathComponent("HEAD"))
        let duplicateName = root.appendingPathComponent("alt/main")
        try Self.addLinked("main", to: git, at: duplicateName, head: commit)
        let detached = try await service.listWorktrees(repoPath: main.path)
        #expect(detached.count == 4)
        #expect(Set(detached.map(\.displayName)).count == 4)
    }

    @Test func linkedReftableWorktreeCanBeReviewedButNotModified() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let main = root.appendingPathComponent("main")
        let git = main.appendingPathComponent(".git")
        let linked = root.appendingPathComponent("linked")
        let config = "[core]\n\tbare = false\n\trepositoryformatversion = 1\n[extensions]\n\trefstorage = reftable\n"
        try Self.write(config, to: git.appendingPathComponent("config"))
        try FileManager.default.createDirectory(at: git.appendingPathComponent("objects"), withIntermediateDirectories: true)
        try Self.addLinked("linked", to: git, at: linked, head: "ref: refs/heads/.invalid")
        for dir in [git, git.appendingPathComponent("worktrees/linked")] {
            try Self.write("ref: refs/heads/.invalid\n", to: dir.appendingPathComponent("HEAD"))
            try Self.write("this repository uses the reftable format\n", to: dir.appendingPathComponent("refs/heads"))
            try Self.write("", to: dir.appendingPathComponent("reftable/tables.list"))
        }
        try Self.write("change\n", to: linked.appendingPathComponent("change"))
        let service = GitService()
        let trees = try await service.listWorktrees(repoPath: linked.path)
        try #require(trees.count == 2)
        #expect(trees.first(where: \.isMain)?.commitUnavailableReason == nil)
        let checkout = try #require(trees.first { $0.path == linked.path })
        #expect(checkout.commitUnavailableReason != nil)
        let changes = try await service.status(worktreePath: linked.path)
        #expect(changes.map { $0.0 } == ["change"])
        await #expect(throws: GitService.GitError.self) {
            try await service.ensureIdentity(name: "Test", email: "test@example.invalid", worktreePath: linked.path)
        }
        await #expect(throws: GitService.GitError.self) {
            try await service.stageFiles(paths: ["change"], worktreePath: linked.path)
        }
        await #expect(throws: GitService.GitError.self) {
            try await service.commit(message: "Blocked", worktreePath: linked.path)
        }
        #expect(try String(contentsOf: git.appendingPathComponent("config"), encoding: .utf8) == config)
        #expect(!FileManager.default.fileExists(atPath: git.appendingPathComponent("worktrees/linked/index").path))
    }

    @Test func linkedCheckoutOfBareRepositoryExcludesBareDirectory() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let git = root.appendingPathComponent(".git")
        try makeGitDir(git, bare: true)
        let linked = root.appendingPathComponent("linked")
        try Self.addLinked("linked", to: git, at: linked, head: "ref: refs/heads/feature")

        let service = GitService()
        let trees = try await service.listWorktrees(repoPath: linked.path)
        #expect(trees.map(\.path) == [linked.path])
        #expect(trees.first?.isMain == false)
        #expect(trees.first?.branch == "feature")
        await #expect(throws: GitService.GitError.self) {
            try await service.listWorktrees(repoPath: root.path)
        }
    }

    @Test func separateGitDirAndStaleLinkDoNotExposeUnrelatedRepository() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let storage = root.appendingPathComponent("storage")
        let git = storage.appendingPathComponent("metadata")
        try makeGitDir(storage.appendingPathComponent(".git"))
        try makeGitDir(git)
        try Self.write("gitdir: storage/metadata\n", to: root.appendingPathComponent(".git"))
        try Self.write("\(storage.path)/.git\n", to: git.appendingPathComponent("worktrees/stale/gitdir"))

        let service = GitService()
        let trees = try await service.listWorktrees(repoPath: root.path)
        #expect(trees.map(\.path) == [root.path])
        #expect(trees.first?.isMain == true)

        let linked = root.appendingPathComponent("linked")
        try Self.addLinked("linked", to: git, at: linked, head: "ref: refs/heads/feature")
        let fromLink = try await service.listWorktrees(repoPath: linked.path)
        #expect(fromLink.map(\.path) == [linked.path])
    }

    @Test func movedCheckoutDoesNotSilentlyOpenItsOldLocation() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let git = root.appendingPathComponent("main/.git")
        try makeGitDir(git)
        let original = root.appendingPathComponent("original")
        let moved = root.appendingPathComponent("moved")
        try Self.addLinked("original", to: git, at: original, head: "ref: refs/heads/topic")
        try FileManager.default.moveItem(at: original, to: moved)
        try makeGitDir(original.appendingPathComponent(".git"))
        await #expect(throws: GitService.GitError.self) {
            try await GitService().listWorktrees(repoPath: moved.path)
        }
    }

    private func makeGitDir(_ git: URL, bare: Bool = false) throws {
        for dir in ["objects", "refs/heads"] {
            try FileManager.default.createDirectory(at: git.appendingPathComponent(dir), withIntermediateDirectories: true)
        }
        try Self.write("ref: refs/heads/main\n", to: git.appendingPathComponent("HEAD"))
        try Self.write("[core]\n\tbare = \(bare)\n", to: git.appendingPathComponent("config"))
    }

    nonisolated static func addLinked(_ name: String, to gitDir: URL, at root: URL, head: String, relative: Bool = false) throws {
        let registration = gitDir.appendingPathComponent("worktrees/\(name)")
        let gitFile = root.appendingPathComponent(".git")
        let link = relative ? "../main/.git/worktrees/\(name)" : registration.path
        let backLink = relative ? "../../../../\(name)/.git" : gitFile.path
        try write("gitdir: \(link)\n", to: gitFile)
        try write("\(backLink)\n", to: registration.appendingPathComponent("gitdir"))
        try write("../..\n", to: registration.appendingPathComponent("commondir"))
        try write("\(head)\n", to: registration.appendingPathComponent("HEAD"))
    }

    private nonisolated static func write(_ contents: String, to url: URL) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try contents.write(to: url, atomically: true, encoding: .utf8)
    }
}
