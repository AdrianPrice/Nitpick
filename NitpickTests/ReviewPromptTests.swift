import Foundation
import Testing
@testable import Nitpick

@MainActor
struct ReviewPromptTests {
    private func review() -> AppState {
        let state = AppState()
        let tree = Worktree(path: "/Example", branch: "main", isMain: true)
        state.repository = Repository(path: tree.path, worktrees: [tree])
        state.selectedWorktree = tree
        let rows = [
            DiffLine(type: .context, content: "nearbyOnly()", oldLineNumber: 7, newLineNumber: 10),
            DiffLine(type: .removed, content: "old(```)", oldLineNumber: 8, newLineNumber: nil),
            DiffLine(type: .added, content: "replacement()", oldLineNumber: nil, newLineNumber: 11)
        ]
        let hunk = DiffHunk(oldStart: 7, oldCount: 2, newStart: 10, newCount: 2, header: "", lines: rows)
        state.diffFiles = [DiffFile(path: "A.swift", status: .modified, hunks: [hunk])]
        state.addComment(on: [rows[1]], in: state.diffFiles[0], hunkLines: rows, text: "Keep the fallback")
        state.addComment(on: [rows[2]], in: state.diffFiles[0], hunkLines: rows, text: "Check for nil")
        return state
    }

    @Test func previewBalancesFencesAndLimitsContextToTheChosenMode() throws {
        let state = review()
        let old = try #require(state.comments.first)
        let plain = state.makePrompt(including: [old.id], context: .none).text
        #expect(plain.contains("old line 8"))
        #expect(plain.contains("Keep the fallback"))
        #expect(!plain.contains("old(```)"))
        #expect(!plain.contains("nearbyOnly()"))
        #expect(!plain.contains("Check for nil"))

        let selected = state.makePrompt(including: [old.id], context: .selected).text
        #expect(selected.contains("\n````\n>- old(```)\n````\n"))
        #expect(!selected.contains("nearbyOnly()"))
        #expect(!selected.contains("replacement()"))

        let nearby = state.quickPrompt()
        #expect(nearby.text == state.makePrompt(including: Set(state.comments.map(\.id)), context: .surrounding).text)
        #expect(nearby.text.contains("Files with feedback: 1 | Requests: 2"))
        #expect(nearby.text.contains("new line 11"))
        #expect(nearby.text.contains(">- old(```)"))
        #expect(nearby.text.contains(">+ replacement()"))
        #expect(nearby.text.components(separatedBy: "nearbyOnly()").count == 2)
    }

    @Test func stalePreviewIsRejectedEvenAfterTextIsRestored() throws {
        let state = review()
        let preview = state.quickPrompt()
        let note = try #require(preview.notes.first)
        let altered = ReviewPrompt(notes: preview.notes, text: preview.text + "extra", context: preview.context)
        let accepted = state.copy(altered) { _ in
            Issue.record("Unpreviewed text reached the clipboard writer")
            return true
        }
        #expect(!accepted)
        state.updateComment(note.id, text: "New request")
        state.updateComment(note.id, text: note.text)
        #expect(state.quickPrompt().text == preview.text)
        #expect(state.quickPrompt().versions != preview.versions)
        let copied = state.copy(preview) { _ in
            Issue.record("A stale preview reached the clipboard writer")
            return true
        }
        #expect(!copied)
        #expect(!state.showCopiedToast)
        #expect(state.comments.allSatisfy { $0.lastCopiedAt == nil })
    }

    @Test func onlySuccessfulCopyMarksTheSelectedVersionAndKeepsAllNotes() throws {
        let state = review()
        let note = try #require(state.comments.last)
        let preview = state.makePrompt(including: [note.id], context: .selected)
        var writes: [String] = []
        let failed = state.copy(preview) { text in
            writes.append(text)
            return false
        }
        #expect(!failed)
        #expect(!state.showCopiedToast)
        #expect(state.comments.allSatisfy { $0.lastCopiedAt == nil && !$0.wasCopied })

        let copied = state.copy(preview) { text in
            writes.append(text)
            return true
        }
        #expect(copied)
        #expect(writes == [preview.text, preview.text])
        #expect(state.showCopiedToast)
        try #require(state.comments.count == 2)
        #expect(state.comments[0].lastCopiedAt == nil)
        #expect(state.comments[1].lastCopiedVersion == note.version)
        #expect(state.comments[1].wasCopied)
        state.updateComment(note.id, text: "Check both branches")
        #expect(!state.comments[1].wasCopied)
    }

    @Test func historicalRequestsRequireExplicitInclusionAndWorkingNotesStayOnTarget() throws {
        let state = review()
        let working = try #require(state.comments.first)
        let commit = CommitInfo(id: String(repeating: "a", count: 40), summary: "Previous change",
                                message: "", date: Date(), authorName: "Fixture")
        state.diffTarget = .commit(commit)
        let file = try #require(state.diffFiles.first)
        state.addComment(on: [file.allLines[0]], in: file, hunkLines: file.allLines, text: "Historical request")
        let historical = try #require(state.currentComments.first)
        let both: Set<UUID> = [working.id, historical.id]
        #expect(state.makePrompt(including: both, context: .none).versions == [historical.version])
        state.diffTarget = .workingTree
        #expect(!state.quickPrompt().text.contains("Historical request"))
        let combined = state.makePrompt(including: both, context: .none)
        #expect(combined.versions == [working.version, historical.version])
        #expect(combined.text.contains("# Commit \(commit.id)"))
        state.setResolved(historical.id, true)
        #expect(state.makePrompt(including: both, context: .none).versions == [working.version])
        state.isLoading = true
        #expect(state.makePrompt(including: both, context: .none).text.isEmpty)
    }

    @Test func missingCodeRequiresExplicitReattachmentBeforeResending() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let repo = root.appending(path: "checkout")
        for folder in [".git/refs/heads", ".git/objects", ".git/info"] {
            try FileManager.default.createDirectory(at: repo.appending(path: folder), withIntermediateDirectories: true)
        }
        for (path, text) in [".git/HEAD": "ref: refs/heads/main\n", ".git/config": "[core]\n bare = false\n",
                             ".git/info/exclude": "!*.swift\n", "A.swift": "before()\n"] {
            try text.write(to: repo.appending(path: path), atomically: true, encoding: .utf8)
        }
        let state = AppState(reviewDirectory: root.appending(path: "reviews"))
        try #require(await state.openRepository(at: repo))
        let file = try #require(state.diffFiles.first)
        state.addComment(on: file.allLines, in: file, hunkLines: file.allLines, text: "Check the return value")
        let note = try #require(state.comments.first)
        #expect(state.status(for: note) == .unchanged)
        #expect(state.eligible(note))
        let preview = state.quickPrompt()
        state.setResolved(note.id, true)
        #expect(state.quickPrompt().text.isEmpty)
        state.setResolved(note.id, false)
        #expect(state.quickPrompt().versions == [note.version])

        try FileManager.default.moveItem(at: repo.appending(path: "A.swift"), to: repo.appending(path: "B.swift"))
        await state.refreshDiff()
        #expect(state.status(for: note) == .missing)
        #expect(!state.eligible(note))
        #expect(state.makePrompt(including: [note.id], context: .selected).text.isEmpty)
        let stale = state.copy(preview) { _ in
            Issue.record("Missing code reached the clipboard writer")
            return true
        }
        #expect(!stale)
        let moved = try #require(state.diffFiles.first { $0.path == "B.swift" })
        state.reattach(note.id, to: moved.allLines, in: moved)
        let updated = try #require(state.quickPrompt().notes.first)
        #expect(updated.id == note.id)
        #expect(updated.version != note.version)
        #expect(updated.filePath == "B.swift")
        #expect(updated.text == note.text)
    }

    @Test func trackedSingleLinePreviewLimitCountsUTF8Bytes() {
        func tracked(_ text: String) -> DiffFile {
            let row = DiffLine(type: .added, content: text, oldLineNumber: nil, newLineNumber: 1)
            let hunk = DiffHunk(oldStart: 0, oldCount: 0, newStart: 1, newCount: 1, header: "", lines: [row])
            return DiffFile(path: "tracked.txt", status: .modified, hunks: [hunk])
        }
        let limit = String(repeating: "é", count: 8_192)
        #expect(tracked(limit).displayLimitReason == nil)
        #expect(tracked(limit + "a").displayLimitReason?.contains("16 KiB") == true)
    }
}

extension ReviewPromptTests {
    @Test func changingOnlyUnicodeNormalizationStillUpdatesTheCopiedVersion() throws {
        let state = review()
        let note = try #require(state.comments.first)
        state.updateComment(note.id, text: "caf\u{e9}")
        let preview = state.quickPrompt()
        let replacement = "cafe\u{301}"
        state.updateComment(note.id, text: replacement)
        #expect(state.comments[0].text.utf8.elementsEqual(replacement.utf8))
        #expect(state.quickPrompt().versions != preview.versions)
        #expect(!state.copy(preview) { _ in true })
    }
}
