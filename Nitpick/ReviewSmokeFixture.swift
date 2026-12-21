#if DEBUG
import Foundation

/// Exercise the normal Git loader in the app's own sandbox. Never accept paths,
/// restore bookmarks, or use the user's saved reviews during the UI smoke test.
enum ReviewSmokeFixture {
    static var enabled: Bool { ProcessInfo.processInfo.environment["NITPICK_REVIEW_SMOKE"] == "1" }

    static func open() async -> AppState {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        let checkout = root.appending(path: "Example")
        let state = AppState(reviewDirectory: root.appending(path: "Reviews"))
        do {
            for path in [".git/objects", ".git/refs/heads", ".git/info"] {
                let folder = checkout.appending(path: path)
                try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            }
            for (path, text) in [
                ".git/HEAD": "ref: refs/heads/main\n",
                ".git/config": "[core]\n\trepositoryformatversion = 0\n\tbare = false\n",
                ".git/info/exclude": "!Example.swift\n",
                "Example.swift": "let count = 1\n"
            ] {
                try text.write(to: checkout.appending(path: path), atomically: true, encoding: .utf8)
            }
            await state.openRepository(at: checkout)
        } catch {
            state.errorMessage = error.localizedDescription
        }
        return state
    }
}
#endif
