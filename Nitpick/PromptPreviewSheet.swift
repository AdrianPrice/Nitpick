import SwiftUI

struct PromptPreviewSheet: View {
    let state: AppState
    @Environment(\.dismiss) private var dismiss
    @State private var included: Set<UUID>
    @State private var context = PromptContext.surrounding
    @State private var failed = false
    @AppStorage("promptPreamble") private var preamble = PromptPreamble.defaultText

    init(state: AppState) {
        self.state = state
        _included = State(initialValue: Set(state.readyToCopy.map(\.id)))
    }

    var body: some View {
        let snapshot = state.makePrompt(including: included, context: context)
        VStack(spacing: 0) {
            HStack {
                VStack(alignment: .leading, spacing: 3) {
                    Text("Review & Copy").font(.title2.bold())
                    Text(state.diffTarget.displayName).lineLimit(1).foregroundStyle(.secondary)
                }
                Spacer()
                Button("Current target") { included = Set(state.readyToCopy.map(\.id)) }
                Button("Select none") { included.removeAll() }
            }
            .padding()
            Divider()
            HSplitView {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 12) {
                        ForEach(state.comments) { note in
                            ReviewNoteCard(state: state, note: note, included: $included)
                        }
                    }
                    .padding()
                }
                .frame(minWidth: 335, idealWidth: 390)
                VStack(alignment: .leading) {
                    Picker("Code", selection: $context) {
                        ForEach(PromptContext.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                    }
                    .pickerStyle(.segmented)
                    if snapshot.notes.isEmpty {
                        ContentUnavailableView("No requests selected", systemImage: "checklist",
                            description: Text("Select open requests. Check changed or missing code before reattaching a note."))
                    } else {
                        ScrollView {
                            Text(verbatim: snapshot.text)
                                .font(.system(.body, design: .monospaced))
                                .textSelection(.enabled)
                                .accessibilityIdentifier("review.markdown")
                                .accessibilityValue(Text(verbatim: snapshot.text))
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .padding(12)
                        }
                        .background(.background, in: RoundedRectangle(cornerRadius: 8))
                    }
                }
                .padding()
                .frame(minWidth: 385)
            }
            Divider()
            HStack {
                let count = Set(snapshot.notes.map(\.filePath)).count
                Text("\(snapshot.notes.count) selected · \(count) files with feedback · \(snapshot.text.count) characters")
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
                Spacer()
                Button("Close") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Copy Prompt") {
                    if state.copy(snapshot) { dismiss() }
                    else { failed = true }
                }
                .disabled(snapshot.notes.isEmpty || state.isLoading)
                .keyboardShortcut(.defaultAction)
            }
            .padding()
        }
        .frame(minWidth: 780, idealWidth: 950, minHeight: 480, idealHeight: 620)
        .onChange(of: preamble) { failed = false }
        .alert("Couldn’t copy the preview", isPresented: $failed) {
            Button("OK") {}
        } message: {
            Text("The review may have changed or the clipboard was unavailable. Check the preview and try again.")
        }
    }
}

private struct ReviewNoteCard: View {
    let state: AppState
    let note: LineComment
    @Binding var included: Set<UUID>
    @Environment(\.dismiss) private var dismiss

    private var active: Bool { note.diffTarget.id == state.diffTarget.id }

    private var status: String {
        guard active else { return note.diffTarget.isWorkingTree ? "Review in working tree" : "Saved revision" }
        switch state.status(for: note) {
        case .unchanged: return "Unchanged"
        case .changed: return "Changed"
        case .missing: return "Cannot locate"
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Toggle(isOn: Binding(get: { state.eligible(note) && included.contains(note.id) }, set: { selected in
                if selected { included.insert(note.id) } else { included.remove(note.id) }
            })) {
                Text(verbatim: note.filePath).fontWeight(.semibold).lineLimit(1).truncationMode(.middle)
            }
            .toggleStyle(.checkbox)
            .disabled(!state.eligible(note))
            Text(note.diffTarget.displayName).font(.caption).lineLimit(1)
            HStack {
                Text(status)
                if note.isResolved { Label("Resolved", systemImage: "checkmark.circle") }
                if note.wasCopied { Label("Copied", systemImage: "clipboard").help(note.lastCopiedAt?.formatted() ?? "") }
            }
            .font(.caption)
            .foregroundStyle(.secondary)
            Text(verbatim: note.text).textSelection(.enabled)
            if active && state.status(for: note) != .unchanged {
                HStack(alignment: .top) {
                    quote("Original", note.hunkContext)
                    quote("Current", state.currentContext(for: note))
                }
            }
            HStack {
                Button(note.isResolved ? "Reopen" : "Resolve") {
                    included.remove(note.id)
                    state.setResolved(note.id, !note.isResolved)
                }
                if !active {
                    Button("Open target") {
                        dismiss()
                        state.selectDiffTarget(note.diffTarget)
                    }
                } else if state.status(for: note) == .unchanged {
                    Button("Go to line") {
                        if let file = state.diffFiles.first(where: { $0.id == note.fileId }) {
                            state.fileFilter = ""
                            state.selectFile(file)
                            state.navigatedCommentId = note.id
                            state.scrollToCommentID = note.id
                            dismiss()
                        }
                    }
                } else if !note.isResolved && !state.diffFiles.isEmpty {
                    Button("Reattach…") {
                        state.fileFilter = ""
                        state.selectFile(state.diffFiles.first { $0.id == note.fileId } ?? state.diffFiles.first)
                        state.pendingReattachment = note.id
                        dismiss()
                    }
                    .disabled(state.diffDraft != nil)
                    .help("Save or cancel your current draft before selecting new lines.")
                }
            }
            .controlSize(.small)
            .disabled(state.isLoading)
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.background, in: RoundedRectangle(cornerRadius: 10))
    }

    private func quote(_ title: String, _ lines: [DiffLine]) -> some View {
        VStack(alignment: .leading) {
            Text(title).font(.caption.bold())
            Text(verbatim: lines.isEmpty ? "Unavailable" : lines.map(\.content).joined(separator: "\n"))
                .font(.system(.caption, design: .monospaced))
                .textSelection(.enabled)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}
