import AppKit

enum PromptContext: String, CaseIterable {
    case surrounding = "Nearby lines"
    case selected = "Selected lines"
    case none = "No code"
}

/// Preview and quick copy pass the exact same immutable draft to the clipboard.
struct ReviewPrompt {
    let notes: [LineComment]
    let text: String
    let context: PromptContext

    var versions: [UUID] { notes.map(\.version) }
}

extension AppState {
    func eligible(_ note: LineComment) -> Bool {
        guard !isLoading, !loadFailed, !note.isResolved else { return false }
        if note.diffTarget.id == diffTarget.id {
            return status(for: note) == .unchanged
        }
        // Historical targets carry the exact commits. Never include an off-screen working tree.
        return !note.diffTarget.isWorkingTree
    }

    func makePrompt(including ids: Set<UUID>, context: PromptContext) -> ReviewPrompt {
        let notes = comments.filter { ids.contains($0.id) && eligible($0) }
        guard let repo = repository, let worktree = selectedWorktree else {
            return ReviewPrompt(notes: [], text: "", context: context)
        }
        let text = PromptGenerator.generate(
            repoName: repo.name, worktree: worktree, comments: notes,
            preamble: UserDefaults.standard.string(forKey: "promptPreamble") ?? PromptPreamble.defaultText,
            context: context
        )
        return ReviewPrompt(notes: notes, text: text, context: context)
    }

    func quickPrompt() -> ReviewPrompt {
        makePrompt(including: Set(readyToCopy.map(\.id)), context: .surrounding)
    }

    func copy(_ prompt: ReviewPrompt, write: @MainActor (String) -> Bool = PromptGenerator.copyToClipboard) -> Bool {
        guard !prompt.text.isEmpty else { return false }
        let current = makePrompt(including: Set(prompt.notes.map(\.id)), context: prompt.context)
        guard current.versions == prompt.versions, current.text.utf8.elementsEqual(prompt.text.utf8), write(prompt.text) else {
            return false
        }
        recordCopied(prompt.notes)
        showCopiedToast = true
        Task {
            try? await Task.sleep(for: .seconds(2))
            showCopiedToast = false
        }
        return true
    }
}
