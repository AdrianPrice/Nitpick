import Foundation
import SwiftGitX
@testable import Nitpick

// Fixture setup only. The application never exposes standalone staging or
// author configuration methods. Tests use them to simulate another Git client.
extension GitService {
    func ensureIdentity(name: String, email: String, worktreePath: String) throws {
        let repo = try SwiftGitX.Repository.open(at: URL(fileURLWithPath: worktreePath))
        try repo.config.set("user.name", to: name)
        try repo.config.set("user.email", to: email)
    }

    func stageFiles(paths: [String], worktreePath: String) throws {
        let repo = try SwiftGitX.Repository.open(at: URL(fileURLWithPath: worktreePath))
        for path in paths { try repo.add(path: path) }
    }

    @discardableResult
    func commit(message: String, worktreePath: String) throws -> String {
        let repo = try SwiftGitX.Repository.open(at: URL(fileURLWithPath: worktreePath))
        return try repo.commit(message: message).id.hex
    }
}
