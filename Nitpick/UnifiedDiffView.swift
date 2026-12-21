import SwiftUI

struct UnifiedDiffView: View {
    let file: DiffFile
    let state: AppState
    var reattachHandler: (([DiffLine], DiffFile, [DiffLine]) -> Void)?

    var body: some View {
        DiffReviewView(file: file, state: state, split: false, reattachHandler: reattachHandler)
    }
}

/// Prepare offsets, syntax and note locations outside the interactive view.
/// Pointer movement and keyboard focus only invalidate the visible rows.
struct DiffReviewView: View {
    let file: DiffFile
    let state: AppState
    let split: Bool
    let reattachHandler: (([DiffLine], DiffFile, [DiffLine]) -> Void)?

    var body: some View {
        let layout = DiffLayout(file: file, split: split)
        let notes = state.comments.filter { $0.fileId == file.id && $0.diffTarget.id == state.diffTarget.id }
        VStack(spacing: 0) {
            DiffRows(
                file: file, state: state, layout: layout,
                syntax: SyntaxHighlightingService.instance().highlightedLines(for: file),
                notes: DiffAnnotations(layout: layout, comments: notes),
                reattachHandler: reattachHandler
            )
            .id(file.id)
            DiffDraftEditor(state: state)
        }
    }
}

/// Only realised rows report geometry. Hit the starting cell directly, then
/// track the pointer vertically while keeping its original column.
final class DiffRowFrames {
    var frames: [Int: CGRect] = [:]

    func row(at positionY: CGFloat, fallback: Int) -> Int {
        var best = fallback
        var distance = CGFloat.infinity
        for (row, frame) in frames {
            if positionY >= frame.minY && positionY < frame.maxY { return row }
            let delta = abs(frame.midY - positionY)
            if delta < distance {
                distance = delta
                best = row
            }
        }
        return best
    }
}

private struct DiffRows: View {
    typealias Position = DiffLayout.Position

    let file: DiffFile
    let state: AppState
    let layout: DiffLayout
    let syntax: [NSAttributedString]
    let notes: DiffAnnotations
    let reattachHandler: (([DiffLine], DiffFile, [DiffLine]) -> Void)?

    @State private var frames = DiffRowFrames()
    @State private var collapsed = Set<Int>()
    @State private var anchor: Position?
    @State private var cursor: Position?
    @State private var selection: DiffLayout.Selection?
    @State private var highlighted = Set<UUID>()
    @State private var feedback: String?
    @FocusState private var focused: Bool
    private let space = "diffRows"

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0) {
                    ForEach(file.hunks.indices, id: \.self) { hunk in
                        header(hunk)
                        if !collapsed.contains(hunk) {
                            ForEach(layout.hunkRows[hunk], id: \.self) { index in
                                row(index)
                                    .id(DiffRowID(index: index))
                            }
                            // Integration: EndOfFileNote(hunk: file.hunks[hunk])
                        }
                    }
                }
                .coordinateSpace(name: space)
                .font(.system(.body, design: .monospaced))
            }
            .focusable()
            .focused($focused)
            .accessibilityHint("Use the arrow keys to move, Shift and arrows to select, and Return to comment.")
            .onChange(of: focused) { _, active in
                if active, cursor == nil { move(step: 1, extend: false, proxy: proxy) }
            }
            .onKeyPress(keys: [.upArrow, .downArrow, .leftArrow, .rightArrow, .return]) { key in
                guard focused, key.modifiers.intersection([.command, .option, .control]).isEmpty else { return .ignored }
                switch key.key {
                case .upArrow, .downArrow:
                    move(step: key.key == .upArrow ? -1 : 1, extend: key.modifiers.contains(.shift), proxy: proxy)
                case .leftArrow, .rightArrow:
                    guard layout.split, let cursor else { return .ignored }
                    let column: DiffLayout.Column = key.key == .leftArrow ? .old : .new
                    if let position = layout.position(at: cursor.row, preferring: column) {
                        select(position, through: position)
                    }
                case .return:
                    performSelection()
                default: return .ignored
                }
                return .handled
            }
            .onChange(of: state.scrollToCommentID, initial: true) { _, note in
                guard let note, let index = notes.lastRow[note] else { return }
                collapsed.remove(layout.rows[index].hunk)
                state.scrollToCommentID = nil
                Task { @MainActor in
                    await Task.yield()
                    proxy.scrollTo(DiffRowID(index: index), anchor: .center)
                }
            }
            .onChange(of: layout.lines.first?.id) {
                // Keep the scroll view in place across focus refreshes; only
                // discard transient coordinates from the previous snapshot.
                anchor = nil
                cursor = nil
                selection = nil
                highlighted = Set(state.diffDraft?.resolve(in: file)?.lines.map(\.id) ?? [])
            }
            .onChange(of: file.hunks.map(\.id)) { collapsed.removeAll() }
            .onChange(of: state.diffDraft.map(ObjectIdentifier.init), initial: true) { _, _ in
                feedback = nil
                if state.diffDraft == nil { selection = nil }
                highlighted = Set(state.diffDraft?.resolve(in: file)?.lines.map(\.id) ?? [])
            }
        }
        if let feedback {
            Text(feedback).font(.callout).padding(6)
        }
    }

    private struct DiffRowID: Hashable { let index: Int }

    private func header(_ index: Int) -> some View {
        let hunk = file.hunks[index]
        let closed = collapsed.contains(index)
        return Button {
            if closed { collapsed.remove(index) }
            else {
                collapsed.insert(index)
                if let cursor, layout.rows.indices.contains(cursor.row), layout.rows[cursor.row].hunk == index {
                    self.cursor = nil
                    anchor = nil
                    selection = nil
                    highlighted = []
                }
            }
        } label: {
            HStack(spacing: 6) {
                Image(systemName: closed ? "chevron.right" : "chevron.down")
                Text("@@ -\(hunk.oldStart),\(hunk.oldCount) +\(hunk.newStart),\(hunk.newCount) @@ \(hunk.header)")
                Spacer()
                if closed { Text("\(hunk.lines.count) lines") }
            }
            .font(.system(.caption, design: .monospaced))
            .foregroundStyle(.secondary)
            .padding(.horizontal, 12)
            .padding(.vertical, 5)
            .background(Color.blue.opacity(0.08))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("\(closed ? "Expand" : "Collapse") hunk at line \(hunk.newStart), \(hunk.lines.count) lines")
    }

    private func row(_ index: Int) -> some View {
        VStack(spacing: 0) {
            HStack(spacing: 0) {
                cell(Position(row: index, column: layout.split ? .old : .unified))
                if layout.split {
                    Divider()
                    cell(Position(row: index, column: .new))
                }
            }
            .fixedSize(horizontal: false, vertical: true)
            .onGeometryChange(for: CGRect.self) { $0.frame(in: .named(space)) } action: { frame in
                frames.frames[index] = frame
            }
            .onDisappear { frames.frames.removeValue(forKey: index) }

            ForEach(notes.byLastRow[index] ?? []) { note in
                comment(note)
            }
        }
    }

    @ViewBuilder
    private func cell(_ position: Position) -> some View {
        if let offset = layout.rows[position.row].offset(position.column) {
            let line = layout.lines[offset]
            let note = notes.byLine[line.id]
            let label = lineLabel(line, at: position)
            HStack(alignment: .top, spacing: 4) {
                if position.column != .new { number(line.oldLineNumber) }
                if position.column != .old { number(line.newLineNumber) }
                Text(line.type == .added ? "+" : line.type == .removed ? "−" : " ")
                    .foregroundStyle(line.type == .added ? Color.green : line.type == .removed ? .red : .secondary)
                if let styled = SyntaxHighlightingService.matchingLine(in: syntax, index: offset, content: line.content) {
                    Text(AttributedString(styled)).frame(maxWidth: .infinity, alignment: .leading)
                } else {
                    Text(verbatim: line.content).frame(maxWidth: .infinity, alignment: .leading)
                }
                if note != nil {
                    Image(systemName: "bubble.left.fill").font(.caption).foregroundStyle(.blue)
                }
            }
            .padding(.vertical, 2)
            .padding(.horizontal, 5)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .background(background(line, at: position))
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 0, coordinateSpace: .named(space))
                    .onChanged { value in
                        let row = frames.row(at: value.location.y, fallback: position.row)
                        select(position, through: Position(row: row, column: position.column))
                    }
                    .onEnded { _ in performSelection() }
            )
            .contextMenu {
                let copyRange = highlighted.contains(line.id) && (selection?.lines.count ?? 0) > 1
                Button(copyRange ? "Copy Lines" : "Copy Line") {
                    let text = copyRange ? selection?.lines.map(\.content).joined(separator: "\n") : line.content
                    guard let text else { return }
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(text, forType: .string)
                }
                if let note {
                    Button("Delete Comment", role: .destructive) { state.deleteComment(note.id) }
                } else {
                    Button("Add Comment") { activate(position) }
                }
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("\(label)\(note == nil ? "" : ", one comment"), \(line.content)")
            .accessibilityAction(named: note == nil ? "Add Comment" : "Show Comment") { activate(position) }
        } else {
            Color.secondary.opacity(0.03).frame(maxWidth: .infinity).accessibilityHidden(true)
        }
    }

    private func number(_ value: Int?) -> some View {
        Text(value.map(String.init) ?? "")
            .font(.system(.caption, design: .monospaced))
            .foregroundStyle(.secondary)
            .frame(width: 44, alignment: .trailing)
    }

    private func lineLabel(_ line: DiffLine, at position: Position) -> String {
        let old = position.column == .old || line.type == .removed
        let number = old ? line.oldLineNumber : line.newLineNumber
        let change = line.type == .added ? "added" : line.type == .removed ? "removed" : "unchanged"
        return "\(old ? "Old" : "New") line \(number ?? 0), \(change)"
    }

    private func background(_ line: DiffLine, at position: Position) -> Color {
        if cursor == position && focused { return .accentColor.opacity(0.3) }
        if highlighted.contains(line.id), anchor == nil || anchor?.column == position.column {
            return .accentColor.opacity(0.18)
        }
        switch line.type {
        case .added: return .green.opacity(0.10)
        case .removed: return .red.opacity(0.10)
        case .context: return .clear
        }
    }

    private func comment(_ note: LineComment) -> some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: "bubble.left.fill").foregroundStyle(.blue)
            Text(note.text).font(.body).frame(maxWidth: .infinity, alignment: .leading)
                .onTapGesture { edit(note) }
            Button("Edit Comment", systemImage: "pencil") { edit(note) }
            .disabled(state.diffDraft != nil)
            Button("Delete Comment", systemImage: "trash", role: .destructive) {
                state.deleteComment(note.id)
            }
            .disabled(state.diffDraft?.editing == note.id)
        }
        .buttonStyle(.plain)
        .labelStyle(.iconOnly)
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
        .background(Color.blue.opacity(state.navigatedCommentId == note.id ? 0.2 : 0.08))
    }

    private func edit(_ note: LineComment) {
        guard state.diffDraft == nil else { return }
        state.diffDraft = DiffDraft(path: file.path, lines: [], editing: note.id, text: note.text)
    }

    private func move(step: Int, extend: Bool, proxy: ScrollViewProxy) {
        var index = (cursor?.row ?? (step > 0 ? -1 : layout.rows.count)) + step
        while layout.rows.indices.contains(index) {
            let row = layout.rows[index]
            if extend, let anchor, layout.rows[anchor.row].hunk != row.hunk { return }
            if !collapsed.contains(row.hunk),
               let position = layout.position(at: index, preferring: cursor?.column ?? .new),
               !extend || anchor == nil || anchor?.column == position.column {
                select(extend ? anchor ?? position : position, through: position)
                proxy.scrollTo(DiffRowID(index: index))
                return
            }
            index += step
        }
    }

    private func select(_ start: Position, through end: Position) {
        if start == anchor, end == cursor, selection != nil { return }
        anchor = start
        cursor = end
        selection = layout.selection(from: start, through: end.row)
        highlighted = Set(selection?.lines.map(\.id) ?? [])
    }

    private func activate(_ position: Position) {
        select(position, through: position)
        performSelection()
    }

    private func performSelection() {
        guard let selection, let first = selection.lines.first, layout.rowForLine[first.id] != nil else { return }
        if let note = selection.lines.lazy.compactMap({ notes.byLine[$0.id] }).first {
            state.navigatedCommentId = note.id
            state.scrollToCommentID = note.id
        } else if let reattachHandler {
            reattachHandler(selection.lines, file, file.hunks[selection.hunk].lines)
        } else if let draft = state.diffDraft, !draft.choosingAnchor, draft.editing != nil || !draft.text.isEmpty {
            anchor = nil
            highlighted = Set(draft.resolve(in: file)?.lines.map(\.id) ?? [])
            self.selection = nil
            feedback = "Save or cancel the current draft before starting another comment."
        } else {
            state.diffDraft = DiffDraft(path: file.path, lines: selection.lines, limited: selection.limited,
                                        text: state.diffDraft?.text ?? "")
        }
    }
}
