import Foundation
import Testing
@testable import Nitpick

struct GitServiceTests {

    @Test func validateRepositoryReportsUnsupportedExtension() async throws {
        let repoURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("nitpick-unknown-ext-\(UUID().uuidString)")
        let gitDir = repoURL.appendingPathComponent(".git")
        defer { try? FileManager.default.removeItem(at: repoURL) }

        // Minimal on-disk repo declaring a repository extension libgit2 doesn't know, so it refuses to open.
        for dir in ["objects", "refs/heads"] {
            try FileManager.default.createDirectory(
                at: gitDir.appendingPathComponent(dir),
                withIntermediateDirectories: true
            )
        }
        try "ref: refs/heads/main\n".write(
            to: gitDir.appendingPathComponent("HEAD"), atomically: true, encoding: .utf8
        )
        try """
            [core]
            \trepositoryformatversion = 1
            \tbare = false
            [extensions]
            \tnitpickunknown = true

            """.write(to: gitDir.appendingPathComponent("config"), atomically: true, encoding: .utf8)

        let error = await #expect(throws: GitService.GitError.self) {
            try await GitService().validateRepository(at: repoURL.path)
        }
        let message = error?.localizedDescription ?? ""
        #expect(message.hasPrefix("Not a git repository: "))
        #expect(message.contains("nitpickunknown"))
    }

    @Test func validateRepositoryRejectsNonRepository() async throws {
        let dirURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("nitpick-empty-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dirURL, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dirURL) }

        await #expect(throws: GitService.GitError.self) {
            try await GitService().validateRepository(at: dirURL.path)
        }
    }
}
