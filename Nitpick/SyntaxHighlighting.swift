import AppKit
import Highlighter

// MARK: - Syntax Highlighting Service

/// Keep at most one bounded, immutable revision. Renderers request all rows once
/// so checking the revision never hashes a file from inside a row's body.
@Observable
final class SyntaxHighlightingService {
    private let highlighter = Highlighter()
    private var currentAppearanceIsDark: Bool
    private struct CacheKey: Equatable {
        let path: String
        let revision: Int
        let dark: Bool
    }
    @ObservationIgnored private var cache: (key: CacheKey, rows: [NSAttributedString])?

    private static let shared = SyntaxHighlightingService()

    static func instance() -> SyntaxHighlightingService { shared }

    private init() {
        currentAppearanceIsDark = NSApp.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        applyTheme()
    }

    private func applyTheme() {
        let theme = currentAppearanceIsDark ? "atom-one-dark" : "atom-one-light"
        highlighter?.setTheme(theme)
        if let font = NSFont.monospacedSystemFont(ofSize: 13, weight: .regular) as NSFont? {
            highlighter?.theme.setCodeFont(font)
        }
    }

    /// Call this when the appearance may have changed to update theme and clear cache.
    func updateAppearanceIfNeeded() {
        let isDark = NSApp.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        if isDark != currentAppearanceIsDark {
            currentAppearanceIsDark = isDark
            applyTheme()
            clearCache()
        }
    }

    /// A nil or failed highlight falls back to the original text in the row.
    func highlightedLines(for file: DiffFile) -> [NSAttributedString] {
        let key = CacheKey(path: file.path, revision: file.diffContentHash, dark: currentAppearanceIsDark)
        if let cache, cache.key == key { return cache.rows }

        let lines = file.allLines
        var size = 0
        for line in lines {
            let bytes = line.content.utf8.count
            size += bytes + 1
            guard bytes <= 4_096, size <= 256 * 1_024 else { return [] }
        }

        let source = lines.map(\.content).joined(separator: "\n")
        guard let attributed = highlighter?.highlight(source, as: languageForFile(file.path)),
              attributed.string.utf8.elementsEqual(source.utf8) else {
            cache = (key, [])
            return []
        }

        // NSAttributedString uses UTF-16 offsets. Advance once, including each
        // newline, even for empty lines or source containing combining marks.
        var offset = 0
        let rows = lines.map { line in
            let range = NSRange(location: offset, length: line.content.utf16.count)
            offset = NSMaxRange(range) + 1
            return Self.stripBackgroundColor(from: attributed.attributedSubstring(from: range))
        }
        cache = (key, rows)
        return rows
    }

    func highlightedLine(for file: DiffFile, lineIndex: Int, content: String) -> NSAttributedString? {
        Self.matchingLine(in: highlightedLines(for: file), index: lineIndex, content: content)
    }

    static func matchingLine(in rows: [NSAttributedString], index: Int, content: String) -> NSAttributedString? {
        guard rows.indices.contains(index), rows[index].string.utf8.elementsEqual(content.utf8) else { return nil }
        return rows[index]
    }

    func clearCache() { cache = nil }

    func clearCache(for fileId: String) {
        if cache?.key.path == fileId { clearCache() }
    }

    /// Remove background color attributes so the diff row's own background shows through.
    private static func stripBackgroundColor(from attr: NSAttributedString) -> NSAttributedString {
        let mutable = NSMutableAttributedString(attributedString: attr)
        let fullRange = NSRange(location: 0, length: mutable.length)
        mutable.removeAttribute(.backgroundColor, range: fullRange)
        return mutable
    }

    // MARK: - Language Detection

    private func languageForFile(_ path: String) -> String? {
        let ext = (path as NSString).pathExtension.lowercased()
        return extensionToLanguage[ext]
        // Return nil to let highlight.js auto-detect
    }

    private let extensionToLanguage: [String: String] = [
        "swift": "swift",
        "m": "objectivec",
        "mm": "objectivec",
        "h": "objectivec",
        "c": "c",
        "cc": "cpp",
        "cpp": "cpp",
        "cxx": "cpp",
        "hpp": "cpp",
        "cs": "csharp",
        "java": "java",
        "kt": "kotlin",
        "kts": "kotlin",
        "go": "go",
        "rs": "rust",
        "py": "python",
        "rb": "ruby",
        "js": "javascript",
        "jsx": "javascript",
        "ts": "typescript",
        "tsx": "typescript",
        "html": "xml",
        "htm": "xml",
        "xml": "xml",
        "css": "css",
        "scss": "scss",
        "less": "less",
        "json": "json",
        "yaml": "yaml",
        "yml": "yaml",
        "toml": "ini",
        "ini": "ini",
        "cfg": "ini",
        "sh": "bash",
        "bash": "bash",
        "zsh": "bash",
        "fish": "bash",
        "ps1": "powershell",
        "sql": "sql",
        "md": "markdown",
        "markdown": "markdown",
        "r": "r",
        "R": "r",
        "lua": "lua",
        "pl": "perl",
        "pm": "perl",
        "php": "php",
        "ex": "elixir",
        "exs": "elixir",
        "erl": "erlang",
        "hs": "haskell",
        "scala": "scala",
        "dart": "dart",
        "groovy": "groovy",
        "gradle": "groovy",
        "tf": "hcl",
        "dockerfile": "dockerfile",
        "Dockerfile": "dockerfile",
        "makefile": "makefile",
        "Makefile": "makefile",
        "cmake": "cmake",
        "proto": "protobuf",
        "graphql": "graphql",
        "gql": "graphql",
        "vue": "xml",
        "svelte": "xml",
    ]
}
