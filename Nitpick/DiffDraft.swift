import SwiftUI

struct DiffDraftScope: Hashable {
    let identity: ReviewIdentity?
    let repository: String?
    let worktree: String?
    let branch: String?
    let target: String

    init(_ state: AppState) {
        identity = state.reviewIdentity
        repository = state.repository?.path
        worktree = state.selectedWorktree?.path
        branch = state.selectedWorktree?.branch
        target = state.diffTarget.id
    }
}

/// A draft lives outside the row hierarchy, so changing layout, refreshing
/// UUIDs, scrolling and switching files cannot silently erase it.
@Observable
final class DiffDraft {
    let path: String
    let original: [DiffLine]
    let limited: Bool
    let editing: UUID?
    var text: String
    var choosingAnchor = false

    init(path: String, lines: [DiffLine], limited: Bool = false, editing: UUID? = nil, text: String = "") {
        self.path = path
        self.original = lines
        self.limited = limited
        self.editing = editing
        self.text = text
    }

    var location: String {
        guard let first = original.first, let last = original.last,
              let start = first.newLineNumber ?? first.oldLineNumber,
              let end = last.newLineNumber ?? last.oldLineNumber else { return path }
        let side = first.newLineNumber == nil ? "old" : "new"
        let range = start == end ? "line \(start)" : "lines \(start)–\(end)"
        return "\(path) · \(side) \(range)"
    }

    /// Match all selected lines within one hunk, on the same side, with exact
    /// source bytes. A moved or ambiguous range needs explicit reselection.
    func resolve(in file: DiffFile?) -> DiffLayout.Selection? {
        guard let file, file.path == path, let first = original.first else { return nil }
        let old = first.newLineNumber == nil
        var result: DiffLayout.Selection?
        for (index, hunk) in file.hunks.enumerated() {
            var matches: [DiffLine] = []
            for line in hunk.lines {
                let number = old ? line.oldLineNumber : line.newLineNumber
                guard let number else { continue }
                let expected = original[matches.count]
                guard number == (old ? expected.oldLineNumber : expected.newLineNumber) else {
                    if matches.isEmpty { continue }
                    return nil
                }
                guard line.type == expected.type, line.content.utf8.elementsEqual(expected.content.utf8) else { return nil }
                matches.append(old ? DiffLine(id: line.id, type: line.type, content: line.content,
                                              oldLineNumber: line.oldLineNumber, newLineNumber: nil) : line)
                if matches.count == original.count {
                    guard result == nil else { return nil }
                    result = .init(lines: matches, hunk: index, limited: limited)
                    break
                }
            }
        }
        return result
    }
}

extension AppState {
    var diffDraft: DiffDraft? {
        get { diffDrafts[DiffDraftScope(self)] }
        set { diffDrafts[DiffDraftScope(self)] = newValue }
    }

    func saveDiffDraft() {
        guard let draft = diffDraft, !draft.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        if let id = draft.editing {
            guard comments.contains(where: { $0.id == id && $0.diffTarget.id == diffTarget.id }) else { return }
            updateComment(id, text: draft.text)
        } else {
            guard let file = selectedFile, let selected = draft.resolve(in: file),
                  !selected.lines.contains(where: { commentForLine($0.id) != nil }) else { return }
            let count = comments.count
            addComment(on: selected.lines, in: file, hunkLines: file.hunks[selected.hunk].lines, text: draft.text)
            guard comments.count > count else { return }
        }
        diffDraft = nil
    }
}

struct DiffDraftEditor: View {
    let state: AppState

    var body: some View {
        if let draft = state.diffDraft {
            let available = draft.editing.map { id in state.comments.contains { $0.id == id } }
                ?? (draft.resolve(in: state.selectedFile) != nil)
            DraftForm(state: state, draft: draft, available: available)
                .id(ObjectIdentifier(draft))
        }
    }
}

private struct DraftForm: View {
    let state: AppState
    @Bindable var draft: DiffDraft
    let available: Bool
    @FocusState private var focused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Label(draft.editing == nil ? "Comment on \(draft.location)" : "Edit comment on \(draft.path)",
                      systemImage: "bubble.left")
                    .lineLimit(1)
                    .truncationMode(.middle)
                if draft.limited {
                    Text("Selection stopped at the hunk or side boundary.")
                }
                Spacer()
                Text("Shift-Return for a new line")
            }
            .font(.caption)
            .foregroundStyle(.secondary)

            if !available {
                HStack {
                    Label("The original selection is unavailable. Your draft is still here.", systemImage: "exclamationmark.triangle")
                    if draft.editing == nil {
                        Button(draft.choosingAnchor ? "Select lines above…" : "Choose new lines") {
                            draft.choosingAnchor = true
                        }
                        .disabled(draft.choosingAnchor)
                    }
                }
                .font(.callout)
            }

            HStack {
                TextField(draft.editing == nil ? "Add a comment..." : "Edit comment...", text: $draft.text, axis: .vertical)
                    .lineLimit(1...5)
                    .accessibilityIdentifier("review.draft")
                    .focused($focused)
                    .onAppear { focused = true }
                    .onKeyPress(.return) {
                        if NSEvent.modifierFlags.contains(.shift) { draft.text += "\n" }
                        else { state.saveDiffDraft() }
                        return .handled
                    }
                Button("Save") { state.saveDiffDraft() }
                    .disabled(!available || draft.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    .keyboardShortcut(.return, modifiers: .command)
                Button("Cancel") { state.diffDraft = nil }
                    .keyboardShortcut(.escape, modifiers: [])
            }
        }
        .padding(10)
        .background(.bar)
    }
}
