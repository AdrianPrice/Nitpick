import Foundation

/// Provides libgit2 with a user-selected global excludes file under App Sandbox.
@MainActor
enum GlobalGitignore {
    private static let bookmarkKey = "globalGitignoreBookmark"
    private static var accessedURL: URL?
    private(set) static var restoreError: String?

    static var currentPath: String? { accessedURL?.path }

    static var accessError: String? {
        if let restoreError { return restoreError }
        guard let path = currentPath else { return nil }
        var isDirectory: ObjCBool = false
        let fm = FileManager.default
        guard fm.fileExists(atPath: path, isDirectory: &isDirectory), !isDirectory.boolValue,
              fm.isReadableFile(atPath: path) else {
            return "The selected global gitignore is unavailable."
        }
        return nil
    }

    // libgit2 reads ~/.gitconfig from the account home even under App Sandbox.
    // Give this process its own XDG directory before the first repository opens.
    private static let configRoot = URL.applicationSupportDirectory.appending(path: "Nitpick/xdg")
    private static let configURL = configRoot.appending(path: "git/config")
    private static var isSandboxed: Bool {
        ProcessInfo.processInfo.environment["APP_SANDBOX_CONTAINER_ID"] != nil
    }

    static func restore() {
        guard isSandboxed else { return }
        guard setenv("XDG_CONFIG_HOME", configRoot.path, 1) == 0 else {
            restoreError = "Could not configure the sandbox's Git settings."
            return
        }

        do {
            guard let data = UserDefaults.standard.data(forKey: bookmarkKey) else {
                try removeConfig()
                return
            }
            try activate(bookmarkData: data)
        } catch {
            // Retain the bookmark so a temporarily unavailable file can be retried next launch.
            try? removeConfig()
            restoreError = "Could not restore the global gitignore. \(error.localizedDescription)"
        }
    }

    static func set(_ url: URL) throws {
        guard isSandboxed else { throw CocoaError(.fileWriteNoPermission) }
        let data = try url.bookmarkData(
            options: .withSecurityScope,
            includingResourceValuesForKeys: nil,
            relativeTo: nil
        )
        try activate(bookmarkData: data)
        NotificationCenter.default.post(name: .globalGitignoreChanged, object: nil)
    }

    static func clear() throws {
        guard isSandboxed else { return }
        try removeConfig()
        accessedURL?.stopAccessingSecurityScopedResource()
        accessedURL = nil
        restoreError = nil
        UserDefaults.standard.removeObject(forKey: bookmarkKey)
        NotificationCenter.default.post(name: .globalGitignoreChanged, object: nil)
    }

    private static func activate(bookmarkData: Data) throws {
        var isStale = false
        let url = try URL(
            resolvingBookmarkData: bookmarkData,
            options: .withSecurityScope,
            relativeTo: nil,
            bookmarkDataIsStale: &isStale
        )

        guard url.startAccessingSecurityScopedResource() else {
            throw CocoaError(.fileReadNoPermission)
        }
        // Keep the previous scope and bookmark until the replacement is usable.
        do {
            guard FileManager.default.isReadableFile(atPath: url.path) else {
                throw CocoaError(.fileReadNoPermission)
            }
            let data = isStale
                ? try url.bookmarkData(options: .withSecurityScope, includingResourceValuesForKeys: nil, relativeTo: nil)
                : bookmarkData
            try writeConfig(excludesFile: url.resolvingSymlinksInPath())
            UserDefaults.standard.set(data, forKey: bookmarkKey)
        } catch {
            url.stopAccessingSecurityScopedResource()
            throw error
        }
        accessedURL?.stopAccessingSecurityScopedResource()
        accessedURL = url
        restoreError = nil
    }

    private static func removeConfig() throws {
        do {
            try FileManager.default.removeItem(at: configURL)
        } catch CocoaError.fileNoSuchFile {
            // No selection has been made yet.
        }
    }

    private static func writeConfig(excludesFile: URL) throws {
        try FileManager.default.createDirectory(
            at: configURL.deletingLastPathComponent(), withIntermediateDirectories: true
        )
        let escaped = excludesFile.path
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"")
            .replacingOccurrences(of: "\n", with: "\\n")
        let contents = "[core]\n\texcludesfile = \"\(escaped)\"\n"
        try contents.write(to: configURL, atomically: true, encoding: .utf8)
    }
}

extension Notification.Name {
    static let globalGitignoreChanged = Notification.Name("globalGitignoreChanged")
}
