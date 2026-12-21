import Foundation
import CryptoKit
import Darwin

/// A checkout path is canonicalised by GitService. Include its directory identity so that
/// replacing a checkout in place does not automatically inherit local source excerpts.
nonisolated struct ReviewIdentity: Codable, Hashable, Sendable {
    let checkout: String
    let directoryID: String
    let gitDirectoryID: String
    let branch: String

    init(checkout: String, branch: String, gitDirectory: URL) throws {
        self.checkout = checkout
        self.branch = branch
        directoryID = try Self.directoryKey(URL(fileURLWithPath: checkout))
        gitDirectoryID = try Self.directoryKey(gitDirectory)
    }

    // Replacing .git or redirecting a linked checkout can change the repository
    // without changing the working directory, branch name, HEAD or visible text.
    static func directoryKey(_ url: URL) throws -> String {
        let path = url.resolvingSymlinksInPath().path
        var info = stat()
        guard lstat(path, &info) == 0, (info.st_mode & S_IFMT) == S_IFDIR else {
            throw CocoaError(.fileReadUnknown)
        }
        let birth = info.st_birthtimespec
        let key = "\(path)\0\(info.st_ino)\0\(birth.tv_sec)\0\(birth.tv_nsec)"
        return ReviewStore.digest(Data(key.utf8))
    }
}

nonisolated struct ReviewDocument: Codable, Sendable {
    let schema: Int
    let identity: ReviewIdentity
    var comments: [LineComment] = []
    var progress: [String: [String: String]] = [:]

    init(identity: ReviewIdentity) {
        schema = 1
        self.identity = identity
    }
}

/// Tracks which bytes were loaded so a failed decode or an external edit cannot be
/// silently overwritten. Writes are serialised by AppState on the main actor.
nonisolated struct ReviewStore: Sendable {
    let identity: ReviewIdentity
    let url: URL
    let legacyURL: URL
    private var loaded: Data?
    private(set) var canSave = false
    var hasSavedDocument: Bool { loaded != nil }

    init(directory: URL, identity: ReviewIdentity) {
        self.identity = identity
        let key = [identity.checkout, identity.directoryID, identity.gitDirectoryID, identity.branch].joined(separator: "\0")
        url = directory.appending(path: "review-\(Self.digest(Data(key.utf8))).json")
        // The old filename used only eight path bytes. Never infer ownership from it.
        let legacyKey = identity.checkout.utf8.suffix(8).map { String(format: "%02x", $0) }.joined()
        legacyURL = directory.appending(path: "comments-\(legacyKey).json")
    }

    static func digest(_ bytes: Data) -> String {
        SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined()
    }

    enum Failure: LocalizedError {
        case wrongIdentity, unsupported, modified

        var errorDescription: String? {
            switch self {
            case .wrongIdentity: "The saved review belongs to a different checkout."
            case .unsupported: "This version of Nitpick cannot read the saved review."
            case .modified: "The saved review changed outside this window."
            }
        }
    }

    struct Loaded: Sendable {
        let session: ReviewStore
        let document: ReviewDocument?
        let warning: String?
        let recoveryURL: URL?
    }

    @concurrent static func open(directory: URL, identity: ReviewIdentity) async -> Loaded {
        var session = Self(directory: directory, identity: identity)
        do {
            let document = try session.load()
            let legacy = !session.hasSavedDocument && FileManager.default.fileExists(atPath: session.legacyURL.path)
            let warning = legacy ? "An older review may belong to another checkout. It has been kept separately." : nil
            return Loaded(session: session, document: document, warning: warning,
                          recoveryURL: legacy ? session.legacyURL : nil)
        } catch {
            return Loaded(session: session, document: nil,
                          warning: "Review unavailable. Edits will stay in memory. \(error.localizedDescription)",
                          recoveryURL: session.url)
        }
    }

    private func bytes() throws -> Data? {
        do {
            return try Data(contentsOf: url)
        } catch CocoaError.fileReadNoSuchFile {
            return nil
        }
    }

    mutating func load() throws -> ReviewDocument {
        canSave = false
        loaded = try bytes()
        var document = ReviewDocument(identity: identity)
        if let loaded {
            struct Header: Decodable { let schema: Int }
            let decoder = JSONDecoder()
            guard try decoder.decode(Header.self, from: loaded).schema == document.schema else {
                throw Failure.unsupported
            }
            document = try decoder.decode(ReviewDocument.self, from: loaded)
            guard document.identity == identity else { throw Failure.wrongIdentity }
        }
        canSave = true
        return document
    }

    mutating func save(_ document: ReviewDocument) throws {
        guard canSave, document.identity == identity else { throw Failure.wrongIdentity }
        let data = try JSONEncoder().encode(document)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        guard try bytes() == loaded else { throw Failure.modified }
        try data.write(to: url, options: .atomic)
        loaded = data
    }

    mutating func forget() throws {
        guard canSave, try bytes() == loaded else { throw Failure.modified }
        if loaded != nil {
            try FileManager.default.removeItem(at: url)
            loaded = nil
        }
    }
}
