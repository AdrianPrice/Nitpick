import SwiftUI
import UniformTypeIdentifiers

struct ContentView: View {
    @State var state = AppState()
    @State private var showClearConfirmation = false
    @State private var confirmation: AppState.ForgetConfirmation?
    @State private var showError = false
    @State private var activeSecurityScopedURL: URL?
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        NavigationSplitView {
            SidebarView(state: state)
        } detail: {
            VStack(spacing: 0) {
                if let id = state.pendingReattachment,
                   let note = state.comments.first(where: { $0.id == id }) {
                    HStack {
                        Label("Select replacement lines for “\(note.text)”", systemImage: "link")
                            .lineLimit(1)
                        Spacer()
                        Button("Cancel") { state.pendingReattachment = nil }
                    }
                    .padding(10)
                    .background(.blue.opacity(0.1))
                }
                detailView
                if state.repository != nil {
                    DiffDraftEditor(state: state)
                    if state.commentCount > 0 { commentActionBar }
                }
            }
        }
        .safeAreaInset(edge: .top, spacing: 0) {
            if let warning = state.reviewWarning {
                HStack {
                    Label(warning, systemImage: "exclamationmark.triangle")
                    Spacer()
                    if let url = state.recoveryURL, FileManager.default.fileExists(atPath: url.path) {
                        Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([url]) }
                    }
                    Button("Retry") { Task { await state.retryReviewStorage() } }
                    Button("Export Review…") {
                        let panel = NSSavePanel()
                        panel.nameFieldStringValue = "Nitpick review.json"
                        panel.allowedContentTypes = [.json]
                        if panel.runModal() == .OK, let url = panel.url {
                            do { try state.exportReview(to: url) }
                            catch { state.errorMessage = error.localizedDescription }
                        }
                    }
                }
                .padding(8)
                .background(.yellow.opacity(0.15))
            }
        }
        .navigationTitle(state.repository?.name ?? "Nitpick")
        .toolbar {
            toolbarContent
        }
        .overlay(alignment: .bottom) {
            if state.showCopiedToast {
                toastView
            }
        }
        .overlay {
            if state.isLoading {
                ProgressView()
                    .controlSize(.large)
            }
        }
        .alert("Error", isPresented: $showError) {
            Button("OK") { state.errorMessage = nil }
        } message: {
            Text(state.errorMessage ?? "")
        }
        .onChange(of: state.errorMessage) { _, newValue in
            showError = newValue != nil
        }
        .alert("Forget this review?", isPresented: $showClearConfirmation, presenting: confirmation) { token in
            Button("Forget Review", role: .destructive) { state.forgetReview(token) }
            Button("Cancel", role: .cancel) {}
        } message: { token in
            Text("Delete comments, drafts and progress for every target on \(token.identity.branch) in \(token.identity.checkout)? This cannot be undone.")
        }
        .onReceive(NotificationCenter.default.publisher(for: .reviewsRemoved)) { notification in
            if let urls = notification.object as? Set<URL> { state.reviewsRemoved(urls) }
        }
        .sheet(isPresented: $state.showPromptPreview) {
            PromptPreviewSheet(state: state)
        }
        .sheet(isPresented: $state.showCommitSheet) {
            CommitSheet(state: state)
        }
        .onChange(of: colorScheme) {
            SyntaxHighlightingService.instance().updateAppearanceIfNeeded()
        }
        .onAppear {
            restoreLastRepo()
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            guard state.repository != nil else { return }
            Task {
                await state.refreshWorktrees()
                await state.refreshDiff()
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: .globalGitignoreChanged)) { _ in
            guard state.repository != nil else { return }
            Task { await state.refreshDiff() }
        }
        .onReceive(NotificationCenter.default.publisher(for: .openRepository)) { _ in
            openRepo()
        }
        .focusedSceneValue(\.appState, state)
    }

    private var reattachHandler: (([DiffLine], DiffFile, [DiffLine]) -> Void)? {
        guard let id = state.pendingReattachment else { return nil }
        return { lines, file, _ in
            state.reattach(id, to: lines, in: file)
            state.pendingReattachment = nil
        }
    }

    // MARK: - Detail View

    @ViewBuilder
    private var detailView: some View {
        if let file = state.selectedFile {
            VStack(spacing: 0) {
                fileHeaderBar(file)
                Divider()

                if let reason = file.displayLimitReason {
                    ContentUnavailableView("Preview Unavailable", systemImage: "doc",
                                           description: Text(reason))
                        .frame(maxHeight: .infinity)
                } else if file.isBinary {
                    ContentUnavailableView(
                        "Binary File",
                        systemImage: "doc.zipper",
                        description: Text("Binary files cannot be displayed as a diff.")
                    )
                    .frame(maxHeight: .infinity)
                } else if file.hunks.isEmpty {
                    ContentUnavailableView("No line changes", systemImage: "doc",
                        description: Text("This change has no text to display. Check the file status or permissions."))
                } else {
                    if state.currentComments.isEmpty && state.diffDraft == nil && state.pendingReattachment == nil {
                        Text("Click or drag lines to comment. Your prompt will include the file, lines and request.")
                            .font(.callout).foregroundStyle(.secondary)
                            .padding(8)
                    }
                    switch state.diffViewMode {
                    case .unified:
                        UnifiedDiffView(file: file, state: state, reattachHandler: reattachHandler)
                    case .sideBySide:
                        SideBySideDiffView(file: file, state: state, reattachHandler: reattachHandler)
                    }
                }
            }
        } else if state.repository != nil {
            if state.isLoading {
                Color.clear
            } else if state.loadFailed {
                ContentUnavailableView("Couldn’t load this review", systemImage: "exclamationmark.triangle",
                                       description: Text("Refresh or choose another target."))
            } else if !state.diffFiles.isEmpty {
                ContentUnavailableView("Select a file", systemImage: "doc.text")
            } else if state.diffTarget.isWorkingTree {
                ContentUnavailableView {
                    Label("Working tree is clean", systemImage: "checkmark.circle")
                } description: {
                    Text(state.recentCommits.isEmpty ? "No commits yet." : "Review committed changes instead.")
                } actions: {
                    if let latest = state.recentCommits.first {
                        Button("Review latest commit") { state.selectDiffTarget(.commit(latest)) }
                    }
                }
            } else {
                ContentUnavailableView("No changes in this comparison", systemImage: "equal.circle")
            }
        } else {
            welcomeView
        }
    }

    // MARK: - Welcome

    private var welcomeView: some View {
        VStack(spacing: 16) {
            Image(systemName: "arrow.triangle.branch")
                .font(.system(size: 48))
                .foregroundStyle(.secondary)
            Text("Open a Git Repository")
                .font(.title2)
            Text("Select changed lines and turn your feedback into a prompt for your coding agent.")
                .foregroundStyle(.secondary)
            Text("Example · Reader.swift, line 12 — Return nil for an empty list.")
                .font(.system(.callout, design: .monospaced))
                .padding(12)
                .background(.quaternary, in: RoundedRectangle(cornerRadius: 8))
            Text("Use File → Open or drag a repository folder here")
                .foregroundStyle(.secondary)
            Button("Open Repository...") {
                openRepo()
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .onDrop(of: [.fileURL], isTargeted: nil) { providers in
            handleDrop(providers)
            return true
        }
    }

    // MARK: - File Header

    private func fileHeaderBar(_ file: DiffFile) -> some View {
        let reviewed = state.isReviewed(file.id)
        let count = state.fileCommentCount(file.id)

        return VStack(alignment: .trailing, spacing: 12) {
            HStack {
                Image(systemName: file.status.symbol)
                    .foregroundStyle(statusColor(file.status))

                Text(file.path)
                    .font(.system(.body, design: .monospaced))
                    .lineLimit(1)

                Spacer()

                Picker("", selection: $state.diffViewMode) {
                    ForEach(DiffViewMode.allCases, id: \.self) { mode in
                        Text(mode.rawValue).tag(mode)
                    }
                }
                .pickerStyle(.segmented)
                .fixedSize()
            }

            HStack {
                if count > 0 {
                    Label("\(count) comment\(count == 1 ? "" : "s")", systemImage: "bubble.left")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                Spacer()

                Button {
                    state.toggleReviewed(file.id)
                } label: {
                    Label(
                        reviewed ? "Reviewed" : "Mark Reviewed",
                        systemImage: reviewed ? "checkmark.circle.fill" : "checkmark.circle"
                    )
                }
                .buttonStyle(.bordered)
                .tint(reviewed ? .green : nil)
                .controlSize(.small)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
    }

    // MARK: - Comment Action Bar

    private var commentActionBar: some View {
        HStack {
            Label("\(state.comments.filter { !$0.isResolved }.count) open · \(state.commentCount) total",
                  systemImage: "bubble.left.and.bubble.right")
                .lineLimit(1)
            Spacer()
            Button("Review & Copy…") { state.previewPrompt() }
                .accessibilityIdentifier("review.open")
                .disabled(state.isLoading)
            Button("Copy \(state.readyToCopy.count)") { state.generatePrompt() }
                .buttonStyle(.borderedProminent)
                .disabled(state.readyToCopy.isEmpty)
                .help("Copy open, unchanged requests from this target with nearby lines")
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .background(.bar)
        .overlay(alignment: .top) { Divider() }
    }

    // MARK: - Toolbar

    @ToolbarContentBuilder
    private var toolbarContent: some ToolbarContent {
        ToolbarItemGroup(placement: .primaryAction) {
            Button {
                openRepo()
            } label: {
                Label("Open Repository", systemImage: "folder")
            }
            .keyboardShortcut("o")
            .help("Open a different repository (Cmd+O)")

            Button {
                Task { await state.refreshDiff() }
            } label: {
                Label("Refresh", systemImage: "arrow.clockwise")
            }
            .keyboardShortcut("r")
            .help("Refresh diffs (Cmd+R)")

            if state.repository != nil {
                Menu {
                    Button("Forget This Review…", role: .destructive) {
                        confirmation = state.forgetConfirmation
                        showClearConfirmation = confirmation != nil
                    }
                    .disabled(state.forgetConfirmation == nil)
                } label: {
                    Label("Review Options", systemImage: "ellipsis.circle")
                }
            }
            if state.selectedWorktree != nil, state.diffTarget.isWorkingTree, state.commitUnavailableReason == nil {
                Button {
                    state.openCommitSheet()
                } label: {
                    Label("Choose Files to Commit…", systemImage: "checklist")
                }
                .disabled(state.isCommitting || state.isLoading || state.diffFiles.isEmpty)
                .help("Choose specific files to commit")
            }
        }
    }

    // MARK: - Toast

    private var toastView: some View {
        Text("Prompt copied to clipboard!")
            .font(.callout.weight(.medium))
            .foregroundStyle(.white)
            .padding(.horizontal, 16)
            .padding(.vertical, 8)
            .background(.blue, in: Capsule())
            .shadow(radius: 4)
            .padding(.bottom, 20)
            .transition(.move(edge: .bottom).combined(with: .opacity))
            .animation(.easeInOut, value: state.showCopiedToast)
    }

}

// MARK: - Repository access

extension ContentView {

    private func openRepo() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        panel.message = "Select a git repository root directory"

        if panel.runModal() == .OK, let url = panel.url {
            Task { await replaceRepository(url) }
        }
    }

    private func handleDrop(_ providers: [NSItemProvider]) {
        providers.first?.loadItem(forTypeIdentifier: "public.file-url", options: nil) { item, _ in
            if let data = item as? Data,
               let url = URL(dataRepresentation: data, relativeTo: nil) {
                Task { @MainActor in await replaceRepository(url) }
            }
        }
    }

    private func replaceRepository(_ url: URL) async {
        guard await state.openRepository(at: url) else { return }
        releaseSecurityScopedResource()
        saveLastRepo(url)
    }

    private func releaseSecurityScopedResource() {
        activeSecurityScopedURL?.stopAccessingSecurityScopedResource()
        activeSecurityScopedURL = nil
    }

    private func saveLastRepo(_ url: URL) {
        // Save a security-scoped bookmark so we can re-access this directory under sandbox
        do {
            let bookmarkData = try url.bookmarkData(
                options: .withSecurityScope,
                includingResourceValuesForKeys: nil,
                relativeTo: nil
            )
            UserDefaults.standard.set(bookmarkData, forKey: "lastRepoBookmark")
            UserDefaults.standard.removeObject(forKey: "lastRepoPath")
        } catch {
            // Fallback: save path (won't work under sandbox on relaunch but keeps old behavior)
            UserDefaults.standard.removeObject(forKey: "lastRepoBookmark")
            UserDefaults.standard.set(url.path, forKey: "lastRepoPath")
        }
    }

    private func restoreLastRepo() {
        #if DEBUG
        if ReviewSmokeFixture.enabled {
            Task { state = await ReviewSmokeFixture.open() }
            return
        }
        #endif
        // Try bookmark first (sandbox-compatible)
        if let bookmarkData = UserDefaults.standard.data(forKey: "lastRepoBookmark") {
            var isStale = false
            guard let url = try? URL(
                resolvingBookmarkData: bookmarkData,
                options: .withSecurityScope,
                relativeTo: nil,
                bookmarkDataIsStale: &isStale
            ) else {
                UserDefaults.standard.removeObject(forKey: "lastRepoBookmark")
                return
            }

            guard url.startAccessingSecurityScopedResource() else { return }
            Task {
                guard await state.openRepository(at: url) else {
                    url.stopAccessingSecurityScopedResource()
                    return
                }
                releaseSecurityScopedResource()
                activeSecurityScopedURL = url
                if isStale { saveLastRepo(url) }
            }
            return
        }

        // Legacy fallback: path-based (pre-sandbox)
        if let path = UserDefaults.standard.string(forKey: "lastRepoPath") {
            let url = URL(fileURLWithPath: path)
            guard FileManager.default.fileExists(atPath: path) else {
                UserDefaults.standard.removeObject(forKey: "lastRepoPath")
                return
            }
            Task { await state.openRepository(at: url) }
        }
    }

    private func statusColor(_ status: FileStatus) -> Color {
        switch status {
        case .added: return .green
        case .modified: return .orange
        case .deleted: return .red
        case .renamed: return .blue
        case .untracked: return .gray
        case .conflicted: return .red
        }
    }
}

// MARK: - Focused Value for keyboard shortcuts from menu

struct AppStateFocusedValueKey: FocusedValueKey {
    typealias Value = AppState
}

extension FocusedValues {
    var appState: AppState? {
        get { self[AppStateFocusedValueKey.self] }
        set { self[AppStateFocusedValueKey.self] = newValue }
    }
}

#Preview {
    ContentView()
}
