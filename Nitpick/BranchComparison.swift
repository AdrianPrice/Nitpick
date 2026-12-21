import Foundation
import SwiftGitX
import libgit2

/// A comparison is a pinned range. A refresh cannot move either end of a saved review.
nonisolated struct BranchComparison: Codable, Hashable, Sendable {
    let baseRef: String
    let mergeBaseID: String
    let headID: String

    var label: String {
        let base = baseRef.hasPrefix("refs/heads/") ? String(baseRef.dropFirst(11)) : String(baseRef.dropFirst(5))
        return "\(base)…\(headID.prefix(8))"
    }
}

extension GitService {
    func comparisonBranches(at path: String) throws -> [String] {
        let repository = try SwiftGitX.Repository.open(at: URL(fileURLWithPath: path))
        return try withRepositoryHandle(repository) { handle in
            var iterator: OpaquePointer?
            guard git_branch_iterator_new(&iterator, handle, GIT_BRANCH_ALL) == 0, let iterator else {
                throw GitError.commandFailed("Cannot list branches.")
            }
            defer { git_branch_iterator_free(iterator) }
            var refs: [String] = []
            while true {
                try Task.checkCancellation()
                var ref: OpaquePointer?
                var kind = GIT_BRANCH_LOCAL
                let code = git_branch_next(&ref, &kind, iterator)
                if code == GIT_ITEROVER.rawValue { break }
                guard code == 0, let ref else { throw GitError.commandFailed("Cannot read a branch.") }
                defer { git_reference_free(ref) }
                guard git_reference_type(ref) == GIT_REFERENCE_DIRECT, git_branch_is_head(ref) == 0,
                      let name = git_reference_name(ref) else { continue }
                refs.append(String(cString: name))
            }
            return refs.sorted()
        }
    }

    func comparison(at path: String, against baseRef: String) throws -> BranchComparison {
        let repository = try SwiftGitX.Repository.open(at: URL(fileURLWithPath: path))
        return try withRepositoryHandle(repository) { handle in
            var head = git_oid()
            var base = git_oid()
            var ancestor = git_oid()
            guard baseRef.hasPrefix("refs/heads/") || baseRef.hasPrefix("refs/remotes/"),
                  git_reference_name_to_id(&base, handle, baseRef) == 0,
                  git_reference_name_to_id(&head, handle, "HEAD") == 0 else {
                throw GitError.commandFailed("One of the branches no longer exists or has no commits.")
            }
            guard git_merge_base(&ancestor, handle, &base, &head) == 0 else {
                throw GitError.commandFailed("No common ancestor was found in this checkout.")
            }
            func hex(_ oid: inout git_oid) -> String {
                String(cString: git_oid_tostr_s(&oid))
            }
            return BranchComparison(baseRef: baseRef, mergeBaseID: hex(&ancestor), headID: hex(&head))
        }
    }

    func diffComparison(at path: String, range: BranchComparison) throws -> [DiffFile] {
        let repository = try SwiftGitX.Repository.open(at: URL(fileURLWithPath: path))
        let start: SwiftGitX.Commit = try repository.show(id: OID(hex: range.mergeBaseID))
        let end: SwiftGitX.Commit = try repository.show(id: OID(hex: range.headID))
        return convertDiff(try repository.diff(from: start, to: end))
    }
}
