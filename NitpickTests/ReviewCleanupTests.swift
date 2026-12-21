import Combine
import Foundation
import Testing
@testable import Nitpick

@MainActor
struct ReviewCleanupTests {
    private let root = FileManager.default.temporaryDirectory.resolvingSymlinksInPath()
        .appending(path: UUID().uuidString)
    private let current = "review-\(String(repeating: "a1", count: 32)).json"

    private func put(_ name: String) throws -> URL {
        let url = root.appending(path: name)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("invalid JSON".utf8).write(to: url)
        return url.standardizedFileURL
    }

    @Test func removesOnlyRecognizedTopLevelReviewFiles() throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let expected = try Set([current, "comments-2f.json", "comments-0123456789abcdef.json"].map(put))
        let others = try [
            "xdg/git/config", "backup/\(current)", "review-short.json", "comments-.json",
            "comments-0123456789abcdef0.json", "comments-g.json", "comments-1234.json\n",
            "\(current).bak", "other.json"
        ].map(put)
        var notifications: [Set<URL>] = []
        let observer = NotificationCenter.default.publisher(for: .reviewsRemoved)
            .compactMap { $0.object as? Set<URL> }.sink { urls in
                if urls.contains(where: { $0.deletingLastPathComponent().path == root.path }) { notifications.append(urls) }
            }
        defer { observer.cancel() }

        let removed = try ReviewCleanup.clear(directory: root)
        #expect(removed == expected)
        #expect(notifications == [expected])
        #expect(expected.allSatisfy { !FileManager.default.fileExists(atPath: $0.path) })
        for url in others { #expect(try Data(contentsOf: url) == Data("invalid JSON".utf8)) }
    }

    @Test func partialFailureLeavesFoldersAndLinksAloneAndReportsDeletedURLs() throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let saved = try put(current)
        let nested = try put("comments-aa.json/inside")
        let link = root.appending(path: "comments-bb.json")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: nested)
        var deleted: Set<URL>?
        let observer = NotificationCenter.default.publisher(for: .reviewsRemoved)
            .sink { deleted = $0.object as? Set<URL> }
        defer { observer.cancel() }

        let failure = #expect(throws: ReviewCleanup.PartialFailure.self) {
            try ReviewCleanup.clear(directory: root)
        }
        #expect(failure?.skipped == 2)
        #expect(deleted == [saved])
        #expect(!FileManager.default.fileExists(atPath: saved.path))
        #expect(try FileManager.default.destinationOfSymbolicLink(atPath: link.path) == nested.path)
        #expect(try Data(contentsOf: nested) == Data("invalid JSON".utf8))
    }

    @Test func missingFolderIsHarmlessAndLinkedReviewFolderIsRejected() throws {
        defer { try? FileManager.default.removeItem(at: root) }
        #expect(try ReviewCleanup.clear(directory: root).isEmpty)
        #expect(!FileManager.default.fileExists(atPath: root.path))
        let outside = try put("other/\(current)")
        let link = root.appending(path: "Nitpick")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: outside.deletingLastPathComponent())
        #expect(throws: (any Error).self) { try ReviewCleanup.clear(directory: link) }
        #expect(try Data(contentsOf: outside) == Data("invalid JSON".utf8))
    }
}
