import Foundation
import libgit2

extension GitService {
    static func eofNote(old: Bool, new: Bool) -> String? {
        switch (old, new) {
        case (true, true): "Both versions lack a final newline."
        case (true, false): "The old version lacks a final newline."
        case (false, true): "The new version lacks a final newline."
        default: nil
        }
    }

    /// Every path in a root commit is an addition, with at most one hunk.
    func rootDiff(_ repo: OpaquePointer, commitID: String) throws -> [DiffFile] {
        var tree: OpaquePointer?
        guard git_revparse_single(&tree, repo, "\(commitID)^{tree}") == 0, let tree else {
            throw GitError.commandFailed("Cannot read the initial commit tree.")
        }
        defer { git_object_free(tree) }
        var diff: OpaquePointer?
        guard git_diff_tree_to_tree(&diff, repo, nil, tree, nil) == 0, let diff else {
            throw GitError.commandFailed("Cannot compare the initial commit with the empty tree.")
        }
        defer { git_diff_free(diff) }

        return try (0..<git_diff_num_deltas(diff)).map { index in
            var patch: OpaquePointer?
            guard git_patch_from_diff(&patch, diff, index) == 0, let patch else {
                throw GitError.commandFailed("Cannot read an initial commit patch.")
            }
            defer { git_patch_free(patch) }
            guard let delta = git_patch_get_delta(patch)?.pointee else {
                throw GitError.commandFailed("Cannot identify an initial commit file.")
            }
            let path = String(cString: delta.new_file.path)
            let binary = (delta.flags & GIT_DIFF_FLAG_BINARY.rawValue) != 0
            var hunks = [DiffHunk]()
            for hunkIndex in 0..<git_patch_num_hunks(patch) {
                var raw: UnsafePointer<git_diff_hunk>?
                var count = 0
                guard git_patch_get_hunk(&raw, &count, patch, hunkIndex) == 0, let hunk = raw?.pointee else {
                    throw GitError.commandFailed("Cannot read changes in \(path).")
                }
                var lines = [DiffLine]()
                var missingLF = false
                for lineIndex in 0..<count {
                    var rawLine: UnsafePointer<git_diff_line>?
                    guard git_patch_get_line_in_hunk(&rawLine, patch, hunkIndex, lineIndex) == 0, let row = rawLine?.pointee else {
                        throw GitError.commandFailed("Cannot read a line in \(path).")
                    }
                    guard UInt32(row.origin) == GIT_DIFF_LINE_ADDITION.rawValue else {
                        missingLF = true
                        continue
                    }
                    let bytes = UnsafeRawBufferPointer(start: row.content, count: row.content_len)
                    var text = String(decoding: bytes, as: UTF8.self)
                    if text.hasSuffix("\n") { text.removeLast() }
                    lines.append(DiffLine(type: .added, content: text, oldLineNumber: nil, newLineNumber: Int(row.new_lineno)))
                }
                hunks.append(DiffHunk(oldStart: 0, oldCount: 0, newStart: Int(hunk.new_start),
                                      newCount: Int(hunk.new_lines), header: "", lines: lines,
                                      eofNote: Self.eofNote(old: false, new: missingLF)))
            }
            return DiffFile(path: path, status: .added, hunks: hunks, isBinary: binary)
        }
    }
}
