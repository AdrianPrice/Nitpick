import Foundation
import Testing
@testable import Nitpick

@MainActor
@Suite(.serialized)
struct ReviewSessionTests {
    private var storage: URL { root.appending(path: "storage") }
    private let git = GitService()
    private let root = FileManager.default.temporaryDirectory
        .resolvingSymlinksInPath().appendingPathComponent(UUID().uuidString)

    private func put(_ text: String, _ url: URL) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try text.write(to: url, atomically: true, encoding: .utf8)
    }

    private func seed(_ repo: URL, content: String = "base\n") async throws -> String {
        let metadata = repo.appendingPathComponent(".git")
        for dir in ["objects", "refs/heads"] {
            try FileManager.default.createDirectory(at: metadata.appendingPathComponent(dir), withIntermediateDirectories: true)
        }
        try put("ref: refs/heads/main\n", metadata.appendingPathComponent("HEAD"))
        try put("[core]\n\trepositoryformatversion = 0\n\tbare = false\n", metadata.appendingPathComponent("config"))
        try put("!*\n", metadata.appendingPathComponent("info/exclude"))
        try await git.ensureIdentity(name: "Review Fixture", email: "review@example.invalid", worktreePath: repo.path)
        try put(content, repo.appendingPathComponent("A.txt"))
        try await git.stageFiles(paths: ["A.txt"], worktreePath: repo.path)
        return try await git.commit(message: "Base", worktreePath: repo.path)
    }

    private func load(_ repo: URL, into state: AppState) async throws {
        state.selectedWorktree = Worktree(path: repo.path, branch: "main", isMain: true)
        await state.refreshDiff()
        try #require(state.errorMessage == nil)
    }

    private func annotate(_ state: AppState) throws {
        let file = try #require(state.diffFiles.first { $0.path == "A.txt" })
        let hunk = try #require(file.hunks.first)
        let line = try #require(hunk.lines.first { $0.type == .added })
        state.addComment(on: [line], in: file, hunkLines: hunk.lines, text: "Note for A")
    }

    @Test func independentReviewsWhileSwitchingAndRelaunching() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let firstRepo = root.appending(path: "first/payments")
        let secondRepo = root.appending(path: "second/payments")
        for repo in [firstRepo, secondRepo] {
            _ = try await seed(repo)
            try put("only in \(repo.deletingLastPathComponent().lastPathComponent)\n", repo.appending(path: "A.txt"))
        }
        let state = AppState(reviewDirectory: storage)
        try #require(await state.openRepository(at: firstRepo))
        try annotate(state)
        state.toggleReviewed("A.txt")
        state.fileFilter = "A"
        #expect(state.quickPrompt().text.contains("only in first"))
        try #require(await state.openRepository(at: secondRepo))
        #expect(state.quickPrompt().text.isEmpty)
        #expect(state.comments.isEmpty)
        #expect(state.reviewedCount == 0)
        #expect(state.fileFilter.isEmpty)
        let fresh = AppState(reviewDirectory: storage)
        try #require(await fresh.openRepository(at: secondRepo))
        #expect(fresh.comments.isEmpty)
        try #require(await fresh.openRepository(at: firstRepo))
        #expect(fresh.readyToCopy.count == 1)
        #expect(fresh.reviewedCount == 1)
        #expect(await fresh.openRepository(at: storage) == false)
        #expect(fresh.selectedWorktree?.path == firstRepo.path)
        #expect(fresh.comments.count == 1)
        #expect(fresh.diffFiles.map(\.path) == ["A.txt"])
    }

    @Test func draftsStayWithOriginalCheckoutAfterDirectoryReplacement() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let repo = root.appending(path: "repo")
        let state = AppState(reviewDirectory: storage)
        _ = try await seed(repo)
        try #require(await state.openRepository(at: repo))
        state.diffDraft = DiffDraft(path: "A.txt", lines: [], text: "original note")
        state.commitMessage = "original message"
        try FileManager.default.moveItem(at: repo, to: root.appending(path: "original"))
        _ = try await seed(repo)
        try #require(await state.openRepository(at: repo))
        #expect(state.diffDraft == nil)
        #expect(state.commitMessage.isEmpty)
        state.diffDraft = DiffDraft(path: "A.txt", lines: [], text: "replacement")
        let token = try #require(state.forgetConfirmation)
        state.forgetReview(token)
        #expect(state.diffDraft == nil)
    }

    @Test func clearAllInvalidatesActiveReviewAndKeepsFutureEdits() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let repo = root.appending(path: "checkout")
        _ = try await seed(repo)
        try put("updated\n", repo.appending(path: "A.txt"))
        let state = AppState(reviewDirectory: storage)
        try #require(await state.openRepository(at: repo))
        try annotate(state)
        let old = try #require(state.forgetConfirmation)
        state.toggleReviewed("A.txt")
        state.forgetReview(old)
        #expect(state.comments.count == 1)
        #expect(state.reviewedCount == 1)
        state.reviewsRemoved(try ReviewCleanup.clear(directory: storage))
        #expect(state.quickPrompt().text.isEmpty)
        #expect(state.reviewedCount == 0)
        try annotate(state)
        let next = AppState(reviewDirectory: storage)
        try #require(await next.openRepository(at: repo))
        #expect(next.comments.count == 1)
        #expect(next.reviewedCount == 0)
    }

    @Test func switchingCommitPreservesOriginalQuote() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let repo = root.appending(path: "checkout")
        _ = try await seed(repo)
        try put("historical\n", repo.appending(path: "A.txt"))
        try await git.stageFiles(paths: ["A.txt"], worktreePath: repo.path)
        let id = try await git.commit(message: "History", worktreePath: repo.path)
        try put("uncommitted\n", repo.appending(path: "A.txt"))
        let state = AppState(reviewDirectory: storage)
        try #require(await state.openRepository(at: repo))
        let commit = try #require(state.recentCommits.first { $0.id == id })
        state.diffTarget = .commit(commit)
        await state.refreshDiff()
        try annotate(state)
        state.toggleReviewed("A.txt")
        let before = try #require(state.comments.first).hunkContext.map(\.content)
        try #require(before.contains("historical"))
        state.diffTarget = .workingTree
        await state.refreshDiff()
        let note = try #require(state.comments.first)
        #expect(note.hunkContext.map(\.content) == before)
        #expect(state.readyToCopy.isEmpty)
        #expect(state.reviewedCount == 0)
        #expect(note.lineIds.isEmpty)
        state.diffTarget = .commit(commit)
        await state.refreshDiff()
        #expect(state.reviewedCount == 1)
        #expect(state.readyToCopy.first?.id == note.id)
        #expect(state.currentContext(for: note).map(\.content) == before)
    }

    @Test func changedMovedMissingAndAmbiguousAnchors() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let repo = root.appending(path: "checkout")
        _ = try await seed(repo)
        let file = repo.appending(path: "A.txt")
        try put("original\n", file)
        let state = AppState(reviewDirectory: storage)
        try #require(await state.openRepository(at: repo))
        try annotate(state)
        state.toggleReviewed("A.txt")
        let note = try #require(state.comments.first)
        try put("changed\n", file)
        await state.refreshDiff()
        #expect(state.status(for: note) == .changed)
        #expect(state.currentContext(for: note).last?.content == "changed")
        #expect(state.readyToCopy.isEmpty)
        #expect(state.changedSinceReview("A.txt"))
        #expect(state.comments.first?.hunkContext.last?.content == "original")
        try put("base\n", file)
        await state.refreshDiff()
        #expect(state.status(for: note) == .missing)
        #expect(state.readyToCopy.isEmpty)

        let line = try #require(note.selectedLines.first)
        let moved = DiffLine(type: .added, content: line.content, oldLineNumber: nil, newLineNumber: 5)
        func fixture(_ lines: [DiffLine]) -> DiffFile {
            let hunk = DiffHunk(oldStart: 1, oldCount: 1, newStart: 1, newCount: 5, header: "", lines: lines)
            return DiffFile(path: note.fileId, status: .modified, hunks: [hunk])
        }
        let quote = Array(note.hunkContext.dropLast()) + [moved]
        let attached = ReviewAnchor.locate(note, in: fixture(quote), base: note.baseRevision)
        #expect(attached.status == .changed)
        #expect(attached.lineIDs.isEmpty)
        let ambiguous = ReviewAnchor.locate(note, in: fixture(quote + quote), base: note.baseRevision)
        #expect(ambiguous.status == .missing)
        #expect(ambiguous.lineIDs.isEmpty)
        #expect(ReviewAnchor.locate(note, in: fixture(quote), base: "different").status == .changed)
    }

    @Test func recordsExactCopiedVersionAndResolution() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let repo = root.appending(path: "checkout")
        _ = try await seed(repo)
        try put("changed\n", repo.appending(path: "A.txt"))
        let state = AppState(reviewDirectory: storage)
        try #require(await state.openRepository(at: repo))
        try annotate(state)
        let note = try #require(state.comments.first)
        state.recordCopied([note])
        state.setResolved(note.id, true)
        let fresh = AppState(reviewDirectory: storage)
        try #require(await fresh.openRepository(at: repo))
        #expect(fresh.comments.first?.wasCopied == true)
        #expect(fresh.comments.first?.isResolved == true)
        #expect(fresh.readyToCopy.isEmpty)
        fresh.setResolved(note.id, false)
        fresh.updateComment(note.id, text: "Different")
        fresh.recordCopied([note])
        #expect(fresh.readyToCopy.first?.wasCopied == false)
    }

    @Test func corruptUnsupportedAndLegacyStoresSurviveRefreshAndEdits() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let repo = root.appending(path: "checkout")
        _ = try await seed(repo)
        try put("new\n", repo.appending(path: "A.txt"))
        let identity = try ReviewIdentity(checkout: repo.path, branch: "main", gitDirectory: repo.appending(path: ".git"))
        let store = ReviewStore(directory: storage, identity: identity)
        try put("older", store.legacyURL)
        let state = AppState(reviewDirectory: storage)
        try #require(await state.openRepository(at: repo))
        #expect(state.recoveryURL == store.legacyURL)
        #expect(state.comments.isEmpty)
        for raw in ["[{\"text\":\"irreplaceable", "{\"schema\":100}"] {
            try put(raw, store.url)
            let fresh = AppState(reviewDirectory: storage)
            try #require(await fresh.openRepository(at: repo))
            try #require(fresh.reviewWarning != nil)
            try annotate(fresh)
            await fresh.refreshDiff()
            #expect(try String(contentsOf: store.url, encoding: .utf8) == raw)
            let export = storage.appending(path: "export.json")
            try fresh.exportReview(to: export)
            let saved = try JSONDecoder().decode(ReviewDocument.self, from: Data(contentsOf: export))
            #expect(saved.comments.first?.text == "Note for A")
        }
        #expect(try String(contentsOf: store.legacyURL, encoding: .utf8) == "older")
    }

    @Test func readsOnlyLinkDestinationAndBoundsUntrackedFiles() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let repo = root.appending(path: "checkout")
        _ = try await seed(repo, content: "private text\n")
        for (path, target) in [("link", "A.txt"), ("broken", "missing")] {
            try FileManager.default.createSymbolicLink(atPath: repo.appending(path: path).path, withDestinationPath: target)
        }
        try put(String(repeating: "x", count: 1_048_577), repo.appending(path: "huge"))
        try put(String(repeating: "a\n", count: 10_001), repo.appending(path: "many"))
        try put(String(repeating: "a", count: 20_000), repo.appending(path: "long"))
        let state = AppState(reviewDirectory: storage)
        try await load(repo, into: state)
        #expect(state.diffFiles.first { $0.path == "link" }?.allLines.map(\.content) == ["A.txt"])
        #expect(state.diffFiles.first { $0.path == "broken" }?.allLines.map(\.content) == ["missing"])
        #expect(state.diffFiles.filter { $0.previewUnavailableReason != nil }.map(\.path) == ["huge", "long", "many"])
    }

    @Test func changingModeOrBinaryBytesInvalidatesReview() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let repo = root.appending(path: "checkout")
        _ = try await seed(repo)
        let file = repo.appending(path: "binary")
        try Data([0, 1]).write(to: file)
        let state = AppState(reviewDirectory: storage)
        try await load(repo, into: state)
        state.toggleReviewed("binary")
        await state.refreshDiff()
        #expect(state.isReviewed("binary"))
        try Data([0, 2]).write(to: file)
        await state.refreshDiff()
        #expect(state.changedSinceReview("binary"))
        state.toggleReviewed("binary")
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: file.path)
        await state.refreshDiff()
        #expect(state.changedSinceReview("binary"))
    }

    @Test func lateSnapshotNeverReplacesActiveReview() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let firstRepo = root.appending(path: "a")
        let secondRepo = root.appending(path: "b")
        for url in [firstRepo, secondRepo] {
            _ = try await seed(url)
            try put(url.lastPathComponent + "\n", url.appending(path: "A.txt"))
        }
        let gate = SnapshotGate()
        let service = git
        let state = AppState(reviewDirectory: storage) { tree, target in
            if tree.path == firstRepo.path { await gate.suspend() }
            return try await service.reviewSnapshot(worktree: tree, target: target)
        }
        state.selectedWorktree = Worktree(path: firstRepo.path, branch: "main", isMain: true)
        let late = Task { await state.refreshDiff() }
        await gate.waitForSuspension()
        let opened = await state.openRepository(at: secondRepo)
        await gate.resume()
        await late.value
        try #require(opened)
        try annotate(state)
        state.toggleReviewed("A.txt")
        #expect(state.selectedWorktree?.path == secondRepo.path)
        #expect(state.diffFiles.first?.allLines.last?.content == "b")
        #expect(state.readyToCopy.first?.lineContent == "b")
        #expect(state.reviewedCount == 1)
        #expect(!state.isLoading)
        let fresh = AppState(reviewDirectory: storage)
        try #require(await fresh.openRepository(at: firstRepo))
        #expect(fresh.comments.isEmpty)
        #expect(fresh.reviewedCount == 0)
    }

    @Test func linkedCheckoutAndBranchSwitchKeepSeparateSessions() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let repo = root.appending(path: "main")
        let linked = root.appending(path: "linked")
        let head = try await seed(repo)
        let metadata = repo.appending(path: ".git")
        try put(head + "\n", metadata.appending(path: "refs/heads/topic"))
        try WorktreeTests.addLinked("linked", to: metadata, at: linked, head: "ref: refs/heads/topic")
        try put("main only\n", repo.appending(path: "A.txt"))
        let state = AppState(reviewDirectory: storage)
        try #require(await state.openRepository(at: repo))
        try annotate(state)
        state.toggleReviewed("A.txt")
        let tree = try #require(state.repository?.worktrees.first { !$0.isMain })
        state.selectWorktree(tree)
        await state.refreshDiff()
        #expect(state.errorMessage == nil)
        #expect(state.selectedWorktree?.path == linked.path)
        #expect(state.comments.isEmpty)
        #expect(state.reviewedCount == 0)
        try #require(await state.openRepository(at: repo))
        #expect(state.readyToCopy.count == 1)
        try put(head + "\n", metadata.appending(path: "refs/heads/other"))
        try put("ref: refs/heads/other\n", metadata.appending(path: "HEAD"))
        await state.refreshDiff()
        #expect(state.selectedWorktree?.branch == "other")
        #expect(state.comments.isEmpty)
        #expect(state.reviewedCount == 0)
    }

    @Test func staleWriterCannotOverwriteChangedReviewAndCanRetry() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let repo = root.appending(path: "main")
        _ = try await seed(repo)
        try put("main only\n", repo.appending(path: "A.txt"))
        let state = AppState(reviewDirectory: storage)
        try #require(await state.openRepository(at: repo))
        let identity = try ReviewIdentity(checkout: repo.path, branch: "main", gitDirectory: repo.appending(path: ".git"))
        let store = ReviewStore(directory: storage, identity: identity)
        try put("external change", store.url)
        try annotate(state)
        #expect(state.reviewWarning != nil)
        #expect(try String(contentsOf: store.url, encoding: .utf8) == "external change")
        #expect(state.comments.count == 1)
        try FileManager.default.moveItem(at: store.url, to: storage.appending(path: "external.json"))
        await state.retryReviewStorage()
        #expect(state.reviewWarning == nil)
        let saved = try JSONDecoder().decode(ReviewDocument.self, from: Data(contentsOf: store.url))
        #expect(saved.comments.first?.text == "Note for A")
    }
}

private actor SnapshotGate {
    private var snapshot: CheckedContinuation<Void, Never>?
    private var waiting: CheckedContinuation<Void, Never>?

    func suspend() async {
        await withCheckedContinuation { continuation in
            snapshot = continuation
            waiting?.resume()
        }
    }

    func waitForSuspension() async {
        guard snapshot == nil else { return }
        await withCheckedContinuation { waiting = $0 }
    }

    func resume() { snapshot?.resume() }
}

extension ReviewSessionTests {
    @Test func replacingOnlyGitMetadataCannotInheritAReviewOrConfirmACommit() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let repo = root.appending(path: "checkout")
        _ = try await seed(repo)
        try put("changed\n", repo.appending(path: "A.txt"))
        let state = AppState(reviewDirectory: storage)
        try #require(await state.openRepository(at: repo))
        try annotate(state)
        state.commitMessage = "private draft"
        state.diffDraft = DiffDraft(path: "A.txt", lines: [], text: "private note")
        let identity = try #require(state.reviewIdentity)
        let plan = try await git.commitSnapshot(worktreePath: repo.path)
        // Keep branch, commit, files, index and working directory identical.
        let original = root.appending(path: "original.git")
        let metadata = repo.appending(path: ".git")
        try FileManager.default.moveItem(at: metadata, to: original)
        try FileManager.default.copyItem(at: original, to: metadata)
        await #expect(throws: GitService.GitError.self) { try await git.validateDisplayedCommit(plan) }
        await state.refreshDiff()
        try #require(state.errorMessage == nil)
        #expect(state.reviewIdentity != identity)
        #expect(state.comments.isEmpty)
        #expect(state.diffDraft == nil)
        #expect(state.commitMessage.isEmpty)
        // Restore the original Git directory and recover its review.
        try FileManager.default.moveItem(at: metadata, to: root.appending(path: "replacement.git"))
        try FileManager.default.moveItem(at: original, to: metadata)
        await state.refreshDiff()
        #expect(state.reviewIdentity == identity)
        #expect(state.comments.count == 1)
        #expect(state.diffDraft?.text == "private note")
        #expect(state.commitMessage == "private draft")
    }
}
