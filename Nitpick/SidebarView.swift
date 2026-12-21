import SwiftUI

// MARK: - Sidebar: Worktree Picker + File List

struct SidebarView: View {
    @Bindable var state: AppState
    @State private var comparing: Worktree?

    @State private var collapsedFolders = Set<String>()

    var body: some View {
        VStack(spacing: 0) {
            if state.repository != nil {
                worktreePicker
                Divider()
                commitPicker
                if !state.diffFiles.isEmpty && !state.loadFailed {
                    Divider()
                    reviewProgress
                    fileFilterField
                    Divider()
                    fileList

                    if state.diffTarget.isWorkingTree {
                        Divider()
                        if let reason = state.commitUnavailableReason {
                            Label(reason, systemImage: "lock")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .lineLimit(3)
                                .help(reason)
                                .padding(10)
                        } else {
                            commitSection
                        }
                    }
                } else {
                    // The detail pane owns clean, loading and failure states.
                    Spacer(minLength: 0)
                }
            } else {
                Spacer(minLength: 0)
            }
        }
        .frame(minWidth: 220, maxHeight: .infinity, alignment: .top)
        .onChange(of: state.selectedWorktree?.path) { collapsedFolders.removeAll() }
        .onChange(of: state.diffTarget.id) { collapsedFolders.removeAll() }
    }

    // MARK: - Worktree Picker

    @ViewBuilder
    private var worktreePicker: some View {
        if let repo = state.repository {
            VStack(alignment: .leading, spacing: 6) {
                Text(repo.name)
                    .font(.headline)
                    .lineLimit(1)

                if repo.worktrees.count > 1 {
                    HStack(spacing: 4) {
                        Picker("Worktree", selection: Binding(
                            get: { state.selectedWorktree },
                            set: { wt in
                                if let wt { state.selectWorktree(wt) }
                            }
                        )) {
                            ForEach(repo.worktrees) { wt in
                                Text(wt.displayName)
                                    .tag(Optional(wt))
                            }
                        }
                        .labelsHidden()
                        .pickerStyle(.menu)

                        revealInFinderButton
                    }
                } else if let wt = state.selectedWorktree {
                    HStack(spacing: 4) {
                        Label(wt.displayName, systemImage: "arrow.triangle.branch")
                            .lineLimit(1)
                            .truncationMode(.middle)
                            .help(wt.displayName)
                            .font(.subheadline)
                            .foregroundStyle(.secondary)

                        Spacer()

                        revealInFinderButton
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
        }
    }

    private var revealInFinderButton: some View {
        Button {
            if let path = state.selectedWorktree?.path {
                NSWorkspace.shared.selectFile(nil, inFileViewerRootedAtPath: path)
            }
        } label: {
            Image(systemName: "folder")
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
        }
        .buttonStyle(.plain)
        .help("Reveal in Finder")
    }

    // MARK: - Commit Picker

    @ViewBuilder
    private var commitPicker: some View {
        if state.repository != nil {
            VStack(alignment: .leading, spacing: 4) {
                Picker("Diff Target", selection: Binding(
                    get: { state.diffTarget },
                    set: { state.selectDiffTarget($0) }
                )) {
                    Text("Uncommitted").tag(DiffTarget.workingTree)

                    if case .comparison(let range) = state.diffTarget {
                        Text(range.label).tag(state.diffTarget)
                    }
                    if case .commit(let selected) = state.diffTarget, !state.recentCommits.contains(selected) {
                        Text("\(selected.shortId) \(selected.summary)").tag(state.diffTarget)
                    }
                    if !state.recentCommits.isEmpty {
                        Divider()
                        ForEach(state.recentCommits) { commit in
                            Text("\(commit.shortId) \(commit.summary)")
                                .lineLimit(1)
                                .tag(DiffTarget.commit(commit))
                        }
                    }
                }
                .labelsHidden()
                .pickerStyle(.menu)
                .help("A commit uses its first parent or the empty tree. Branches use the merge base.")

                Button("Compare branch…") { comparing = state.selectedWorktree }
                    .buttonStyle(.link)
                    .disabled(state.selectedWorktree == nil || state.isLoading)
                    .sheet(item: $comparing) { checkout in
                        BranchComparisonSheet(checkout: checkout) { range in
                            guard state.selectedWorktree?.path == checkout.path,
                                  state.selectedWorktree?.branch == checkout.branch else { return }
                            state.selectDiffTarget(.comparison(range))
                        }
                    }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
        }
    }

    // MARK: - File navigation

    private var reviewProgress: some View {
        HStack(spacing: 6) {
            Text("\(state.reviewedCount) of \(state.diffFiles.count) reviewed")
                .font(.caption.monospacedDigit())
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .help("Review progress includes all files in this diff.")
            Spacer(minLength: 0)
            Button {
                state.selectNextUnreviewed()
            } label: {
                Label("Next", systemImage: "arrow.right")
            }
            .controlSize(.small)
            .accessibilityLabel("Next Unreviewed")
            .help("Next unreviewed file matching the filter (⇧⌘U)")
            .disabled(!state.canSelectNextUnreviewed)
        }
        .padding(.horizontal, 12)
        .padding(.top, 6)
    }

    private var fileFilterField: some View {
        HStack {
            TextField("Filter files…", text: $state.fileFilter)
                .textFieldStyle(.plain)
            if !state.fileFilter.isEmpty {
                Button("Clear Filter", systemImage: "xmark.circle.fill") { state.fileFilter = "" }
                    .labelStyle(.iconOnly)
                    .buttonStyle(.plain)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
    }

    private var fileList: some View {
        let counts = state.currentComments.reduce(into: [String: Int]()) { counts, comment in
            counts[comment.fileId, default: 0] += 1
        }
        let tree = FileTreeNode.buildTree(from: state.filteredFiles) { counts[$0, default: 0] }
        return ScrollViewReader { proxy in
            List(selection: Binding(
                get: { state.selectedFileId },
                set: { id in
                    // A filter can temporarily hide the selection. Keep its detail and draft.
                    if let id, let file = state.diffFiles.first(where: { $0.id == id }) {
                        state.selectFile(file)
                    }
                }
            )) {
                ForEach(tree.children) { node in
                    FileTreeRow(node: node, state: state, collapsedFolders: $collapsedFolders)
                }
            }
            .listStyle(.sidebar)
            .onChange(of: state.selectedFileId) { _, id in
                guard let id else { return }
                // Reveal just the destination's ancestors when navigating by shortcut.
                collapsedFolders = collapsedFolders.filter { !id.hasPrefix($0) }
                Task { @MainActor in
                    await Task.yield()
                    guard state.selectedFileId == id else { return }
                    proxy.scrollTo(id)
                }
            }
            .overlay {
                if tree.children.isEmpty && !state.isLoading {
                    VStack(spacing: 6) {
                        Text("No matching files").foregroundStyle(.secondary)
                        Button("Clear Filter") { state.fileFilter = "" }
                            .buttonStyle(.link)
                    }
                }
            }
        }
    }

    // MARK: - Commit Section

    private var commitSection: some View {
        Button {
            state.openCommitSheet()
        } label: {
            Label("Choose Files to Commit…", systemImage: "checklist")
                .frame(maxWidth: .infinity)
        }
        .disabled(state.isCommitting || state.isLoading || state.diffFiles.isEmpty)
        .padding(12)
    }
}

extension AppState {
    var canSelectNextUnreviewed: Bool {
        !isLoading && !loadFailed && filteredFiles.contains { $0.id != selectedFileId && !isReviewed($0.id) }
    }
}

// MARK: - File Tree Model

struct FileTreeNode: Identifiable {
    let id: String // Relative path, ending in / for folders.
    let name: String
    let file: DiffFile? // non-nil for leaf nodes
    let commentCount: Int
    var children: [FileTreeNode]

    var isFolder: Bool { file == nil }

    /// Builds a tree from a flat list of DiffFiles, collapsing single-child folders.
    static func buildTree(
        from files: [DiffFile],
        commentCounts: (String) -> Int
    ) -> FileTreeNode {
        var root = FileTreeNode(id: "", name: "", file: nil, commentCount: 0, children: [])

        for file in files {
            let components = file.path.split(separator: "/").map(String.init)
            insert(
                components: components,
                file: file,
                commentCount: commentCounts(file.id),
                into: &root
            )
        }

        // Collapse single-child directories (e.g. "src/components" instead of "src" > "components")
        collapse(&root)

        return root
    }

    private static func insert(
        components: [String],
        file: DiffFile,
        commentCount: Int,
        into node: inout FileTreeNode
    ) {
        guard !components.isEmpty else { return }

        if components.count == 1 {
            // Leaf node — this is a file
            let leaf = FileTreeNode(
                id: file.id,
                name: components[0],
                file: file,
                commentCount: commentCount,
                children: []
            )
            node.children.append(leaf)
        } else {
            // Intermediate folder
            let folderName = components[0]
            if let idx = node.children.firstIndex(where: { $0.isFolder && $0.name == folderName }) {
                insert(
                    components: Array(components.dropFirst()),
                    file: file,
                    commentCount: commentCount,
                    into: &node.children[idx]
                )
            } else {
                var folder = FileTreeNode(
                    id: node.id + folderName + "/",
                    name: folderName,
                    file: nil,
                    commentCount: 0,
                    children: []
                )
                insert(
                    components: Array(components.dropFirst()),
                    file: file,
                    commentCount: commentCount,
                    into: &folder
                )
                node.children.append(folder)
            }
        }
    }

    /// Collapse folders that have a single child folder into "parent/child" combined nodes.
    private static func collapse(_ node: inout FileTreeNode) {
        // Recurse first
        for index in node.children.indices {
            collapse(&node.children[index])
        }

        // Collapse: if this folder has exactly one child and that child is also a folder
        for index in node.children.indices {
            while node.children[index].isFolder
                    && node.children[index].children.count == 1
                    && node.children[index].children[0].isFolder {
                let child = node.children[index].children[0]
                node.children[index] = FileTreeNode(
                    id: child.id,
                    name: "\(node.children[index].name)/\(child.name)",
                    file: nil,
                    commentCount: 0,
                    children: child.children
                )
            }
        }
    }
}

// MARK: - File Tree Row

struct FileTreeRow: View {
    let node: FileTreeNode
    let state: AppState
    @Binding var collapsedFolders: Set<String>

    private var expanded: Binding<Bool> {
        Binding(
            get: { !collapsedFolders.contains(node.id) },
            set: { open in
                if open { collapsedFolders.remove(node.id) }
                else { collapsedFolders.insert(node.id) }
            }
        )
    }

    var body: some View {
        if node.isFolder {
            DisclosureGroup(isExpanded: expanded) {
                ForEach(node.children) { child in
                    FileTreeRow(node: child, state: state, collapsedFolders: $collapsedFolders)
                }
            } label: {
                folderLabel
            }
        } else if let file = node.file {
            let reviewed = state.isReviewed(file.id)
            FileRow(file: file, fileName: node.name, commentCount: node.commentCount,
                    isReviewed: reviewed, changedSinceReview: state.changedSinceReview(file.id))
                .tag(file.id)
                .contextMenu {
                    Button(reviewed ? "Mark as Unreviewed" : "Mark as Reviewed") {
                        state.toggleReviewed(file.id)
                    }
                }
        }
    }

    private var folderLabel: some View {
        HStack(spacing: 6) {
            Image(systemName: "folder")
                .foregroundStyle(.secondary)
                .font(.system(size: 12))

            Text(node.name)
                .lineLimit(1)
                .truncationMode(.tail)
                .font(.system(.body, design: .monospaced))
                .foregroundStyle(.secondary)
        }
    }
}

// MARK: - File Row

struct FileRow: View {
    let file: DiffFile
    let fileName: String
    let commentCount: Int
    let isReviewed: Bool
    let changedSinceReview: Bool

    var body: some View {
        HStack(spacing: 6) {
            if isReviewed {
                Image(systemName: "checkmark.circle.fill")
                    .foregroundStyle(.green)
                    .font(.system(size: 12))
            } else {
                Image(systemName: file.status.symbol)
                    .foregroundStyle(statusColor)
                    .font(.system(size: 12))
            }

            VStack(alignment: .leading, spacing: 2) {
                Text(fileName)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .font(.system(.body, design: .monospaced))
                if changedSinceReview {
                    Text("Changed Since Review")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            if file.addedCount > 0 || file.removedCount > 0 {
                HStack(spacing: 2) {
                    if file.addedCount > 0 {
                        Text("+\(file.addedCount)")
                            .foregroundStyle(.green)
                    }
                    if file.removedCount > 0 {
                        Text("-\(file.removedCount)")
                            .foregroundStyle(.red)
                    }
                }
                .font(.caption.monospacedDigit())
            }

            if commentCount > 0 {
                Text("\(commentCount)")
                    .font(.caption2.weight(.bold))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 5)
                    .padding(.vertical, 1)
                    .background(.blue, in: Capsule())
            }
        }
        .padding(.vertical, 2)
        .help(file.path)
        .accessibilityElement(children: .combine)
        .accessibilityValue(isReviewed ? "Reviewed" : file.status.label)
        .opacity(isReviewed ? 0.75 : 1.0)
    }

    private var statusColor: Color {
        switch file.status {
        case .added: return .green
        case .modified: return .orange
        case .deleted: return .red
        case .renamed: return .blue
        case .untracked: return .gray
        case .conflicted: return .red
        }
    }
}
