import Foundation
import SwiftUI
import Observation

// MARK: - App State

@MainActor
@Observable
final class AppState {
    var repository: Repository?
    var selectedWorktree: Worktree?
    var diffFiles: [DiffFile] = []
    var selectedFile: DiffFile?
    var selectedFileId: String?
    var diffTarget: DiffTarget = .workingTree
    var recentCommits: [CommitInfo] = []
    var comments: [LineComment] = []
    var isLoading = false
    var errorMessage: String?
    var showCopiedToast = false
    var showPromptPreview = false
    var previewPromptText = ""
    var fileFilter: String = ""
    var diffViewMode: DiffViewMode = .unified
    private var progress: [String: [String: String]] = [:]
    private var fingerprints: [String: String] = [:]
    private var anchors: [UUID: ReviewAnchor] = [:]
    private(set) var baseRevision: String?
    private(set) var reviewWarning: String?
    private(set) var recoveryURL: URL?
    private var store: ReviewStore?
    private var hasUnsavedChanges = false
    private var storageRevision = UUID()
    private let reviewDirectory: URL
    private var request = UUID()
    private var pendingRefresh: Task<Void, Never>?
    private var opening = false
    private let loadSnapshot: @Sendable (Worktree, DiffTarget) async throws -> ReviewSnapshot
    var navigatedCommentId: UUID?  // set by next/previousComment, observed by diff views

    // Commit
    var showCommitSheet = false
    var commitMessage = ""
    var selectedFilesForCommit: Set<String> = []  // file paths to stage
    var isCommitting = false
    var commitError: String?
    private var gitignoreUnavailable = false
    private var displayedCommit: CommitSnapshot? {
        didSet {
            if showCommitSheet && confirmingCommit != displayedCommit { confirmingCommit = nil }
        }
    }
    private var confirmingCommit: CommitSnapshot?
    private var commitBlock: String?
    private(set) var commitIdentity = CommitIdentity(name: "", email: "")
    private var commitDrafts: [String: String] = [:]

    var confirmingBranch: String { confirmingCommit?.branch ?? "" }

    var commitUnavailableReason: String? {
        if gitignoreUnavailable {
            return "Global gitignore unavailable. Choose the file again or remove it in Settings to enable commits."
        }
        if let reason = selectedWorktree?.commitUnavailableReason ?? commitBlock { return reason }
        if showCommitSheet && (confirmingCommit == nil || confirmingCommit != displayedCommit) {
            return "The checkout changed. Close this sheet and review the latest changes."
        }
        return nil
    }

    // Computed
    var filteredFiles: [DiffFile] {
        fileFilter.isEmpty
            ? diffFiles
            : diffFiles.filter { $0.path.localizedCaseInsensitiveContains(fileFilter) }
    }

    var currentComments: [LineComment] { comments.filter { $0.diffTarget.id == diffTarget.id } }
    var readyToCopy: [LineComment] {
        guard !isLoading else { return [] }
        return currentComments.filter { !$0.isResolved && status(for: $0) == .unchanged }
    }
    func status(for note: LineComment) -> AnchorStatus { anchors[note.id]?.status ?? .missing }
    func currentContext(for note: LineComment) -> [DiffLine] { anchors[note.id]?.context ?? [] }

    var commentCount: Int { comments.count }

    var commentedFileCount: Int {
        Set(comments.map(\.filePath)).count
    }

    var commentedTargetCount: Int {
        Set(comments.map(\.diffTarget)).count
    }

    func commentsForFile(_ fileId: String) -> [LineComment] {
        currentComments.filter { $0.fileId == fileId }
    }

    func commentForLine(_ lineId: UUID) -> LineComment? {
        comments.first { $0.diffTarget.id == diffTarget.id && $0.lineIds.contains(lineId) }
    }

    func fileCommentCount(_ fileId: String) -> Int {
        comments.filter { $0.fileId == fileId && $0.diffTarget.id == diffTarget.id }.count
    }

    private let gitService: GitService

    init(
        reviewDirectory: URL = URL.applicationSupportDirectory.appending(path: "Nitpick"),
        loadSnapshot: (@Sendable (Worktree, DiffTarget) async throws -> ReviewSnapshot)? = nil
    ) {
        let service = GitService()
        self.gitService = service
        self.reviewDirectory = reviewDirectory
        self.loadSnapshot = loadSnapshot ?? { try await service.reviewSnapshot(worktree: $0, target: $1) }
    }

    // MARK: - Actions

    private func beginRequest(opening: Bool = false) -> UUID {
        pendingRefresh?.cancel()
        request = UUID()
        self.opening = opening
        isLoading = true
        return request
    }

    private func finishRequest(_ id: UUID) {
        guard request == id else { return }
        opening = false
        isLoading = false
        pendingRefresh = nil
    }

    @discardableResult
    func openRepository(at url: URL) async -> Bool {
        let id = beginRequest(opening: true)
        defer { finishRequest(id) }
        let path = url.resolvingSymlinksInPath().path
        do {
            let worktrees = try await gitService.listWorktrees(repoPath: path)
            guard id == request, let opened = worktrees.first(where: { $0.path == path }) else { return false }
            return try await publish(worktree: opened, target: .workingTree, id: id,
                                     newRepo: Repository(path: path, worktrees: worktrees))
        } catch {
            if id == request { errorMessage = error.localizedDescription }
            return false
        }
    }

    func refreshWorktrees() async {
        guard let repo = repository, !opening else { return }
        let id = request
        do {
            let worktrees = try await gitService.listWorktrees(repoPath: repo.path)
            guard id == request else { return }
            repository?.worktrees = worktrees
            if let current = selectedWorktree, !worktrees.contains(current), let first = worktrees.first {
                selectWorktree(first)
            }
        } catch {
            if id == request { errorMessage = error.localizedDescription }
        }
    }

    func selectWorktree(_ worktree: Worktree) {
        guard canLeaveSession() else { return }
        resetSession(for: worktree)
        selectedWorktree = worktree
        recentCommits = []
        selectDiffTarget(.workingTree)
    }

    func selectDiffTarget(_ target: DiffTarget) {
        guard let worktree = selectedWorktree else { return }
        let id = beginRequest()
        showPromptPreview = false
        previewPromptText = ""
        showCommitSheet = false
        displayedCommit = nil
        diffTarget = target
        diffFiles = []
        fingerprints = [:]
        anchors = [:]
        fileFilter = ""
        navigatedCommentId = nil
        selectFile(nil)
        pendingRefresh = Task {
            await refresh(worktree: worktree, target: target, id: id)
        }
    }

    func refreshDiff() async {
        guard !opening, let worktree = selectedWorktree else { return }
        let id = beginRequest()
        await refresh(worktree: worktree, target: diffTarget, id: id)
    }

    private func refresh(worktree: Worktree, target: DiffTarget, id: UUID) async {
        defer { finishRequest(id) }
        do {
            _ = try await publish(worktree: worktree, target: target, id: id)
        } catch {
            guard request == id else { return }
            // Never silently substitute HEAD for a selected commit.
            anchors = [:]
            displayedCommit = nil
            commitBlock = "Refresh the checkout before committing."
            diffFiles = []
            selectFile(nil)
            errorMessage = error.localizedDescription
        }
    }

    private func publish(worktree: Worktree, target: DiffTarget, id: UUID, newRepo: Repository? = nil) async throws -> Bool {
        guard request == id else { return false }
        let snapshot = try await loadSnapshot(worktree, target)
        guard request == id, !Task.isCancelled else { return false }
        if store?.identity != snapshot.identity {
            let loaded = await ReviewStore.open(directory: reviewDirectory, identity: snapshot.identity)
            guard request == id, !Task.isCancelled else { return false }
            guard canLeaveSession() else {
                throw GitService.GitError.commandFailed("Retry saving or export your unsaved review before switching checkouts.")
            }
            resetSession(for: snapshot.worktree)
            install(loaded)
        }
        if let newRepo { repository = newRepo }
        selectedWorktree = snapshot.worktree
        diffTarget = target
        baseRevision = snapshot.baseRevision
        recentCommits = snapshot.commits
        diffFiles = snapshot.files
        fingerprints = snapshot.fingerprints
        displayedCommit = snapshot.commit
        commitBlock = snapshot.commitBlock
        gitignoreUnavailable = GlobalGitignore.accessError != nil
        selectedFilesForCommit.formIntersection(diffFiles.map(\.path))
        remapCommentsToNewDiff()
        selectFile(diffFiles.first { $0.id == selectedFileId } ?? diffFiles.first)
        errorMessage = nil
        return true
    }

    private func resetSession(for worktree: Worktree) {
        store = nil
        comments = []
        anchors = [:]
        progress = [:]
        fingerprints = [:]
        baseRevision = nil
        recoveryURL = nil
        reviewWarning = nil
        fileFilter = ""
        navigatedCommentId = nil
        showPromptPreview = false
        previewPromptText = ""
        resetCommitSession(for: worktree)
        selectFile(nil)
    }

    private func canLeaveSession() -> Bool {
        if hasUnsavedChanges { saveComments() }
        if hasUnsavedChanges { errorMessage = "Retry saving or export your unsaved review before switching checkouts." }
        return !hasUnsavedChanges
    }

    func addComment(on lines: [DiffLine], in file: DiffFile, hunkLines: [DiffLine], text: String) {
        guard let comment = makeComment(on: lines, in: file, text: text) else { return }
        comments.append(comment)
        anchors[comment.id] = ReviewAnchor(status: .unchanged, context: comment.hunkContext, lineIDs: comment.lineIds)
        saveComments()
    }

    private func makeComment(id: UUID = UUID(), on lines: [DiffLine], in file: DiffFile,
                             text: String) -> LineComment? {
        guard let first = lines.first, let last = lines.last,
              let active = diffFiles.first(where: { $0.path == file.path }),
              let hunk = active.hunks.first(where: { $0.lines.contains(first) }),
              Set(lines).isSubset(of: Set(hunk.lines)) else {
            errorMessage = "Choose lines in one current diff hunk before saving this comment."
            return nil
        }
        let ids = Set(lines.map(\.id))
        guard !currentComments.contains(where: { $0.id != id && !$0.lineIds.isDisjoint(with: ids) }) else {
            errorMessage = "A selected line already has a comment."
            return nil
        }
        let context = ReviewAnchor.context(for: lines, in: hunk.lines)
        guard !context.isEmpty else { return nil }
        return LineComment(id: id, fileId: file.id, lineIds: ids, filePath: file.path,
                           startLineNumber: first.newLineNumber ?? first.oldLineNumber,
                           endLineNumber: last.newLineNumber ?? last.oldLineNumber,
                           lineType: first.type, lineContent: first.content, text: text, hunkContext: context,
                           diffTarget: diffTarget, selectedLines: lines, baseRevision: baseRevision)
    }

    func setResolved(_ id: UUID, _ resolved: Bool) {
        guard let i = comments.firstIndex(where: { $0.id == id }) else { return }
        comments[i].isResolved = resolved
        saveComments()
    }

    func recordCopied(_ snapshot: [LineComment]) {
        let versions = Set(snapshot.map(\.version))
        let copied = comments.indices.filter { versions.contains(comments[$0].version) }
        guard !copied.isEmpty else { return }
        let date = Date()
        for i in copied {
            comments[i].lastCopiedAt = date
            comments[i].lastCopiedVersion = comments[i].version
        }
        saveComments()
    }

    func reattach(_ id: UUID, to lines: [DiffLine], in file: DiffFile) {
        guard let i = comments.firstIndex(where: { $0.id == id }),
              comments[i].diffTarget.id == diffTarget.id,
              var replacement = makeComment(id: id, on: lines, in: file, text: comments[i].text)
        else { return }
        replacement.lastCopiedAt = comments[i].lastCopiedAt
        replacement.lastCopiedVersion = comments[i].lastCopiedVersion
        comments[i] = replacement
        anchors[id] = ReviewAnchor(status: .unchanged, context: replacement.hunkContext, lineIDs: replacement.lineIds)
        saveComments()
    }

    func updateComment(_ commentId: UUID, text: String) {
        guard let index = comments.firstIndex(where: { $0.id == commentId }), comments[index].text != text else { return }
        comments[index].text = text
        comments[index].version = UUID()
        saveComments()
    }

    func deleteComment(_ commentId: UUID) {
        comments.removeAll { $0.id == commentId }
        anchors.removeValue(forKey: commentId)
        saveComments()
    }

    private var preamble: String {
        UserDefaults.standard.string(forKey: "promptPreamble") ?? PromptPreamble.defaultText
    }

    func generatePrompt() {
        guard let repo = repository, let worktree = selectedWorktree else { return }
        let prompt = PromptGenerator.generate(
            repoName: repo.name,
            worktree: worktree,
            diffTarget: diffTarget,
            files: diffFiles,
            comments: readyToCopy,
            preamble: preamble
        )
        guard !prompt.isEmpty else {
            errorMessage = "There are no unchanged open comments for this target."
            return
        }
        PromptGenerator.copyToClipboard(prompt)
        showCopiedToast = true

        // Auto-dismiss toast
        Task {
            try? await Task.sleep(for: .seconds(2))
            showCopiedToast = false
        }
    }

    func previewPrompt() {
        refreshPreviewText()
        showPromptPreview = true
    }

    func refreshPreviewText() {
        guard let repo = repository, let worktree = selectedWorktree else { return }
        previewPromptText = PromptGenerator.generate(
            repoName: repo.name,
            worktree: worktree,
            diffTarget: diffTarget,
            files: diffFiles,
            comments: readyToCopy,
            preamble: preamble
        )
    }

    func copyPromptFromPreview() {
        let preview = previewPromptText
        refreshPreviewText()
        guard !preview.isEmpty, preview == previewPromptText else {
            showPromptPreview = false
            errorMessage = "The review changed. Check your preview before copying."
            return
        }
        PromptGenerator.copyToClipboard(previewPromptText)
        showPromptPreview = false
        showCopiedToast = true

        Task {
            try? await Task.sleep(for: .seconds(2))
            showCopiedToast = false
        }
    }

    func clearComments() {
        comments.removeAll()
        anchors.removeAll()
        saveComments()
    }

    // MARK: - Commit

    private func resetCommitSession(for worktree: Worktree) {
        if let old = selectedWorktree { commitDrafts[old.path] = commitMessage }
        commitMessage = commitDrafts[worktree.path] ?? ""
        showCommitSheet = false
        selectedFilesForCommit.removeAll()
        displayedCommit = nil
        confirmingCommit = nil
        commitBlock = nil
        commitError = nil
    }

    func openCommitSheet() {
        guard diffTarget.isWorkingTree, !isCommitting, !isLoading, commitUnavailableReason == nil,
              let snapshot = displayedCommit, snapshot.worktreePath == selectedWorktree?.path else { return }
        confirmingCommit = snapshot
        selectedFilesForCommit.removeAll()
        commitError = nil
        commitIdentity = CommitIdentity(name: UserDefaults.standard.string(forKey: "gitAuthorName") ?? "",
                                        email: UserDefaults.standard.string(forKey: "gitAuthorEmail") ?? "")
        showCommitSheet = true
    }

    func performCommit() async {
        guard showCommitSheet, !isCommitting, !isLoading, diffTarget.isWorkingTree,
              let snapshot = confirmingCommit, snapshot.worktreePath == selectedWorktree?.path else { return }
        gitignoreUnavailable = GlobalGitignore.accessError != nil
        guard commitUnavailableReason == nil else { return }
        isCommitting = true
        commitError = nil
        defer { isCommitting = false }
        do {
            try await gitService.commit(snapshot, paths: selectedFilesForCommit, message: commitMessage,
                                        identity: commitIdentity)
            commitDrafts.removeValue(forKey: snapshot.worktreePath)
            guard confirmingCommit == snapshot else { return }
            showCommitSheet = false
            confirmingCommit = nil
            commitMessage = ""
            selectedFilesForCommit.removeAll()
            await refreshDiff()
        } catch {
            if confirmingCommit == snapshot { commitError = error.localizedDescription }
        }
    }

    var reviewedCount: Int { diffFiles.filter { isReviewed($0.id) }.count }

    func toggleReviewed(_ fileId: String) {
        guard let fingerprint = fingerprints[fileId] else { return }
        progress[diffTarget.id, default: [:]][fileId] = isReviewed(fileId) ? nil : fingerprint
        saveComments()
    }

    func isReviewed(_ fileId: String) -> Bool {
        guard let previous = progress[diffTarget.id]?[fileId] else { return false }
        return previous == fingerprints[fileId]
    }

    func changedSinceReview(_ fileId: String) -> Bool {
        progress[diffTarget.id]?[fileId] != nil && !isReviewed(fileId)
    }

    func selectNextUnreviewed() {
        let files = filteredFiles
        let offset = files.firstIndex { $0.id == selectedFileId }.map { $0 + 1 } ?? 0
        let ordered = files.dropFirst(offset) + files.prefix(offset)
        if let next = ordered.first(where: { !isReviewed($0.id) }) { selectFile(next) }
    }

    // Navigate to next/previous comment
    func nextComment() {
        let sorted = commentsSortedForNavigation()
        guard !sorted.isEmpty else { return }

        // Find the current position: navigatedCommentId, or first comment in current file
        let currentIdx: Int?
        if let navId = navigatedCommentId {
            currentIdx = sorted.firstIndex(where: { $0.id == navId })
        } else if let file = selectedFile {
            currentIdx = sorted.firstIndex(where: { $0.fileId == file.id }).map { $0 - 1 }
        } else {
            currentIdx = nil
        }

        let nextIdx = (currentIdx.map { $0 + 1 } ?? 0)
        guard nextIdx < sorted.count else { return }

        let comment = sorted[nextIdx]
        if selectedFile?.id != comment.fileId {
            selectFile(diffFiles.first { $0.id == comment.fileId })
        }
        navigatedCommentId = comment.id
    }

    func previousComment() {
        let sorted = commentsSortedForNavigation()
        guard !sorted.isEmpty else { return }

        let currentIdx: Int?
        if let navId = navigatedCommentId {
            currentIdx = sorted.firstIndex(where: { $0.id == navId })
        } else if let file = selectedFile {
            currentIdx = sorted.lastIndex(where: { $0.fileId == file.id }).map { $0 + 1 }
        } else {
            currentIdx = nil
        }

        let prevIdx = (currentIdx.map { $0 - 1 } ?? sorted.count - 1)
        guard prevIdx >= 0 else { return }

        let comment = sorted[prevIdx]
        if selectedFile?.id != comment.fileId {
            selectFile(diffFiles.first { $0.id == comment.fileId })
        }
        navigatedCommentId = comment.id
    }

    private func commentsSortedForNavigation() -> [LineComment] {
        let fileOrder = Dictionary(diffFiles.enumerated().map { ($0.element.id, $0.offset) }, uniquingKeysWith: { f, _ in f })
        return comments.sorted {
            let f0 = fileOrder[$0.fileId] ?? Int.max
            let f1 = fileOrder[$1.fileId] ?? Int.max
            if f0 != f1 { return f0 < f1 }
            return ($0.startLineNumber ?? 0) < ($1.startLineNumber ?? 0)
        }
    }

    /// Central selection method — keeps selectedFile and selectedFileId in sync.
    func selectFile(_ file: DiffFile?) {
        selectedFile = file
        selectedFileId = file?.id
    }

    // MARK: - Helpers

    private func remapCommentsToNewDiff() {
        let byPath = Dictionary(diffFiles.map { ($0.path, $0) }, uniquingKeysWith: { first, _ in first })
        anchors = [:]
        for i in comments.indices {
            let note = comments[i]
            comments[i].lineIds = []
            guard note.diffTarget.id == diffTarget.id, let file = byPath[note.filePath] else { continue }
            let match = ReviewAnchor.locate(note, in: file, base: baseRevision)
            anchors[note.id] = match
            comments[i].lineIds = match.lineIDs
        }
    }

    // MARK: - Comment Persistence

    private var reviewDocument: ReviewDocument? {
        guard let store else { return nil }
        var document = ReviewDocument(identity: store.identity)
        document.comments = comments
        document.progress = progress
        return document
    }

    func saveComments() {
        guard let document = reviewDocument else { return }
        storageRevision = UUID()
        hasUnsavedChanges = true
        do {
            guard store?.canSave == true else { return }
            try store?.save(document)
            hasUnsavedChanges = false
            reviewWarning = nil
            recoveryURL = nil
        } catch {
            reviewWarning = "Review edits are unsaved. \(error.localizedDescription)"
            recoveryURL = store?.url
        }
    }

    private func install(_ loaded: ReviewStore.Loaded) {
        store = loaded.session
        comments = loaded.document?.comments ?? []
        progress = loaded.document?.progress ?? [:]
        reviewWarning = loaded.warning
        recoveryURL = loaded.recoveryURL
    }

    func retryReviewStorage() async {
        guard let store else { return }
        if hasUnsavedChanges, store.canSave {
            saveComments()
            return
        }
        let id = request
        let revision = storageRevision
        let loaded = await ReviewStore.open(directory: reviewDirectory, identity: store.identity)
        guard request == id, revision == storageRevision, self.store?.identity == store.identity else { return }
        if hasUnsavedChanges {
            // Never discard a local edit or overwrite a repaired review during recovery.
            guard loaded.session.canSave, !loaded.session.hasSavedDocument else {
                reviewWarning = "Export unsaved edits before retrying. The original review has been preserved."
                return
            }
            self.store = loaded.session
            saveComments()
        } else if loaded.document != nil {
            install(loaded)
            remapCommentsToNewDiff()
        } else {
            reviewWarning = loaded.warning
            recoveryURL = loaded.recoveryURL
        }
    }

    func exportReview(to destination: URL) throws {
        guard let document = reviewDocument, destination != store?.url, destination != store?.legacyURL else {
            throw CocoaError(.fileWriteNoPermission)
        }
        try JSONEncoder().encode(document).write(to: destination, options: .atomic)
        storageRevision = UUID()
        hasUnsavedChanges = false
    }

    func forgetReview() {
        do {
            try store?.forget()
            storageRevision = UUID()
            previewPromptText = ""
            showPromptPreview = false
            comments = []
            anchors = [:]
            progress = [:]
            hasUnsavedChanges = false
            reviewWarning = nil
            recoveryURL = nil
        } catch {
            errorMessage = error.localizedDescription
        }
    }

}

enum DiffViewMode: String, CaseIterable {
    case unified = "Unified"
    case sideBySide = "Side by Side"
}
