import SwiftUI

/// Git's missing-newline marker is metadata. Keeping it outside the line
/// geometry also prevents users from anchoring a comment to a synthetic row.
struct EndOfFileNote: View {
    let hunk: DiffHunk

    var body: some View {
        if let note = hunk.eofNote {
            Text(note)
                .font(.caption.italic())
                .foregroundStyle(.secondary)
                .padding(.horizontal)
                .padding(.vertical, 4)
        }
    }
}
