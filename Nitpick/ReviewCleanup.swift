import Darwin
import Foundation
import SwiftUI

extension Notification.Name {
    static let reviewsRemoved = Notification.Name("reviewsRemoved")
}

@MainActor
enum ReviewCleanup {
    struct PartialFailure: LocalizedError {
        let skipped: Int
        let removed: Int

        var errorDescription: String? {
            "Deleted \(removed) review files. Skipped \(skipped) items. Check permissions, folders or links."
        }
    }

    /// Serialize deletion with review saves. Even a partial failure must invalidate
    /// every window whose saved file was successfully removed.
    @discardableResult
    static func clear(directory: URL = URL.applicationSupportDirectory.appending(path: "Nitpick")) throws -> Set<URL> {
        var removed: Set<URL> = []
        defer { NotificationCenter.default.post(name: .reviewsRemoved, object: removed) }

        guard directory.isFileURL else { throw CocoaError(.fileReadUnsupportedScheme) }
        let folder = open(directory.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW_ANY | O_CLOEXEC)
        guard folder >= 0 else {
            if errno == ENOENT { return [] }
            throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno))
        }
        defer { close(folder) }

        // The same directory contains Git configuration. Match only known review
        // names and unlink individual regular files relative to the pinned folder.
        let names = try FileManager.default.contentsOfDirectory(atPath: directory.path)
        let reviewName = #/(?:review-[a-fA-F0-9]{64}|comments-[a-fA-F0-9]{1,16})\.json/#
        var skipped = 0
        for name in names where name.wholeMatch(of: reviewName) != nil {
            var info = stat()
            guard fstatat(folder, name, &info, AT_SYMLINK_NOFOLLOW) == 0,
                  info.st_mode & S_IFMT == S_IFREG,
                  unlinkat(folder, name, 0) == 0 else {
                skipped += 1
                continue
            }
            removed.insert(directory.appending(path: name).standardizedFileURL)
        }
        if skipped > 0 { throw PartialFailure(skipped: skipped, removed: removed.count) }
        return removed
    }
}

struct ReviewCleanupButton: View {
    @State private var confirming = false
    @State private var message: String?
    @State private var failure: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Button("Delete All Saved Reviews…", role: .destructive) { confirming = true }
                .alert("Delete all saved reviews?", isPresented: $confirming) {
                    Button("Delete All Reviews", role: .destructive) { deleteReviews() }
                    Button("Cancel", role: .cancel) {}
                } message: {
                    Text("""
                    This deletes notes, code excerpts and review progress for every repository on this Mac, \
                    including older and unreadable review files. Affected reviews lose unsaved edits and drafts. \
                    Export anything you want to keep first. This cannot be undone.
                    """)
                }
            if let failure {
                Label(failure, systemImage: "exclamationmark.triangle").foregroundStyle(.red)
            } else if let message {
                Text(message).foregroundStyle(.secondary)
            }
        }
    }

    private func deleteReviews() {
        failure = nil
        message = nil
        do {
            let removed = try ReviewCleanup.clear()
            message = removed.isEmpty ? "No saved reviews found." : "Deleted all saved reviews."
        } catch {
            failure = error.localizedDescription
        }
    }
}
