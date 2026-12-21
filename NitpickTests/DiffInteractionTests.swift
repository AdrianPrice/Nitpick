import AppKit
import Testing
@testable import Nitpick

@MainActor
struct DiffInteractionTests {
    private func fixture(_ value: String = "let x = 2", path: String = "A.swift") -> DiffFile {
        let first = DiffHunk(oldStart: 8, oldCount: 3, newStart: 12, newCount: 4, header: "", lines: [
            DiffLine(type: .context, content: "func test() {", oldLineNumber: 8, newLineNumber: 12),
            DiffLine(type: .removed, content: "let x = 1", oldLineNumber: 9, newLineNumber: nil),
            DiffLine(type: .added, content: value, oldLineNumber: nil, newLineNumber: 13),
            DiffLine(type: .added, content: "print(x)", oldLineNumber: nil, newLineNumber: 14),
            DiffLine(type: .context, content: "}", oldLineNumber: 10, newLineNumber: 15)
        ])
        let second = DiffHunk(oldStart: 40, oldCount: 0, newStart: 45, newCount: 1, header: "", lines: [
            DiffLine(type: .added, content: "test()", oldLineNumber: nil, newLineNumber: 45)
        ])
        return DiffFile(path: path, status: .modified, hunks: [first, second])
    }

    @Test func highlightingTracksCurrentRevisionAndNeverSubstitutesContent() throws {
        let service = SyntaxHighlightingService.instance()
        defer { service.clearCache() }
        for code in ["let x = 2", "let x = 3", "let x = 2"] {
            let file = fixture(code)
            let line = try #require(service.highlightedLine(for: file, lineIndex: 2, content: code))
            #expect(line.string == code)
            #expect(service.highlightedLine(for: file, lineIndex: 2, content: "different") == nil)
        }
        #expect(service.highlightedLines(for: fixture(String(repeating: "a", count: 5000))).isEmpty)
    }

    @Test func pairedReplacementsUseTheClickedColumn() throws {
        let file = fixture()
        let layout = DiffLayout(file: file, split: true)
        let old = try #require(layout.selection(from: .init(row: 1, column: .old), through: 1))
        let new = try #require(layout.selection(from: .init(row: 1, column: .new), through: 1))
        #expect(old.lines.map(\.content) == ["let x = 1"])
        #expect(new.lines.map(\.content) == ["let x = 2"])
        #expect(old.lines.first?.oldLineNumber == 9)
        #expect(new.lines.first?.newLineNumber == 13)
        #expect(layout.selection(from: .init(row: 2, column: .old), through: 2) == nil)

        let state = AppState()
        state.diffFiles = [file]
        state.addComment(on: new.lines, in: file, hunkLines: file.hunks[new.hunk].lines, text: "Why 2?")
        let comment = try #require(state.comments.first)
        #expect(comment.lineContent == "let x = 2")
        #expect(comment.startLineNumber == 13)
        #expect(comment.lineType == .added)
    }

    @Test func rangesLockSideAndHunkInBothDirections() throws {
        let file = fixture()
        let split = DiffLayout(file: file, split: true)
        let old = try #require(split.selection(from: .init(row: 3, column: .old), through: 0))
        #expect(old.lines.compactMap(\.oldLineNumber) == [8, 9, 10])
        #expect(old.lines.compactMap(\.newLineNumber).isEmpty)
        #expect(old.lines.map(\.id) == [file.allLines[0].id, file.allLines[1].id, file.allLines[4].id])
        let new = try #require(split.selection(from: .init(row: 1, column: .new), through: 4))
        #expect(new.limited)
        #expect(new.lines.compactMap(\.newLineNumber) == [13, 14, 15])

        let unified = DiffLayout(file: file, split: false)
        let changed = try #require(unified.selection(from: .init(row: 1, column: .unified), through: 3))
        #expect(changed.limited)
        #expect(changed.lines.map(\.type) == [.removed])
        let hunk = try #require(unified.selection(from: .init(row: 5, column: .unified), through: 2))
        #expect(hunk.limited)
        #expect(hunk.lines.map(\.content) == ["test()"])
    }

    @Test func wrappedRowsUseRenderedHeight() {
        let frames = DiffRowFrames()
        frames.frames = [2: CGRect(x: 0, y: 20, width: 400, height: 60),
                         3: CGRect(x: 0, y: 80, width: 400, height: 20)]
        #expect(frames.row(at: 79, fallback: 1) == 2)
        #expect(frames.row(at: 80, fallback: 1) == 3)
    }

    @Test func draftSurvivesRefreshButRequiresReselectionAfterAChange() throws {
        let state = AppState()
        let original = fixture()
        let draft = DiffDraft(path: original.path, lines: [original.allLines[2]], text: "Why 2?")
        state.diffDraft = draft
        state.selectFile(fixture("let x = 3"))
        state.saveDiffDraft()
        #expect(state.comments.isEmpty)
        #expect(state.diffDraft?.text == "Why 2?")
        let fresh = fixture()
        state.diffFiles = [fresh]
        state.selectFile(fresh)
        state.saveDiffDraft()
        let comment = try #require(state.comments.first)
        #expect(comment.lineIds == [fresh.allLines[2].id])
        #expect(comment.text == "Why 2?")
        #expect(state.diffDraft == nil)
    }

    @Test func draftCannotMoveBetweenCheckouts() {
        let state = AppState()
        state.selectedWorktree = Worktree(path: "/one", branch: "main", isMain: true)
        state.diffDraft = DiffDraft(path: "A.swift", lines: [fixture().allLines[1]], text: "Original draft")
        state.selectedWorktree = Worktree(path: "/two", branch: "main", isMain: false)
        #expect(state.diffDraft == nil)
        state.selectedWorktree = Worktree(path: "/one", branch: "main", isMain: true)
        #expect(state.diffDraft?.text == "Original draft")
    }

    @Test func navigationKeepsCursorAfterScrollAndExcludesOtherTargets() throws {
        let state = AppState()
        let first = fixture()
        let second = fixture(path: "B.swift")
        state.diffFiles = [first, second]
        state.selectFile(first)
        for index in [0, 1, 2] {
            state.addComment(on: [first.allLines[index]], in: first, hunkLines: first.hunks[0].lines, text: "Test")
        }
        state.addComment(on: [second.allLines[0]], in: second, hunkLines: second.hunks[0].lines, text: "Next file")
        let ids = state.comments.map(\.id)
        let target = DiffTarget.commit(.init(id: "abcdef", summary: "", message: "", date: Date(), authorName: ""))
        state.comments.append(LineComment(fileId: first.id, lineIds: [first.allLines[3].id], filePath: first.path,
                                         startLineNumber: 14, endLineNumber: 14, lineType: .added, lineContent: "print(x)",
                                         text: "Historical", hunkContext: first.allLines, diffTarget: target))
        for expected in ids {
            state.nextComment()
            #expect(state.scrollToCommentID == expected)
            state.scrollToCommentID = nil
        }
        try #require(ids.count == 4)
        #expect(state.selectedFileId == second.id)
        state.previousComment()
        #expect(state.selectedFileId == first.id)
        #expect(state.scrollToCommentID == ids[2])
    }
}
