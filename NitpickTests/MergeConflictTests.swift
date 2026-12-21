import Foundation
import Testing
@testable import Nitpick

// Two real Git branches changed the same line of A.txt. Keep their loose
// objects and unmerged index in the fixture so the hosted sandbox needs no CLI.
@MainActor
struct MergeConflictTests {
    @Test(arguments: [true, false])
    func conflictedIndexBlocksWritesEvenWithoutMergeMetadata(keepMergeHead: Bool) async throws {
        let repo = FileManager.default.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: repo) }
        // swiftlint:disable line_length
        let files = [
            ".git/AUTO_MERGE": "N2FmMGFjNjM2OWRkMzgzM2JiYWEwMGZiNjk2ZWYwNDk1NWU0NmM3Ywo=",
            ".git/HEAD": "cmVmOiByZWZzL2hlYWRzL21haW4K",
            ".git/MERGE_HEAD": "MzdmYzljZjBiY2RkYjNlZDE2ZDM2ZGMzMDQyZjE2NDE5NDYwMmRiOQo=",
            ".git/MERGE_MODE": "",
            ".git/MERGE_MSG": "TWVyZ2UgYnJhbmNoICdmZWF0dXJlJwoKIyBDb25mbGljdHM6CiMJQS50eHQK",
            ".git/ORIG_HEAD": "ZTVkY2MwZjEzZGJmZjAyMzc0ODY2MWM2MDNjOWVmMWY0MDZmMGUwZAo=",
            ".git/config": "W2NvcmVdCglyZXBvc2l0b3J5Zm9ybWF0dmVyc2lvbiA9IDAKCWZpbGVtb2RlID0gdHJ1ZQoJYmFyZSA9IGZhbHNlCglsb2dhbGxyZWZ1cGRhdGVzID0gdHJ1ZQoJaWdub3JlY2FzZSA9IHRydWUKCXByZWNvbXBvc2V1bmljb2RlID0gdHJ1ZQpbdXNlcl0KCW5hbWUgPSBMYWIKCWVtYWlsID0gbGFiQGV4YW1wbGUuaW52YWxpZAo=",
            ".git/index": "RElSQwAAAAIAAAADAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAACBpAAAAAAAAAAAAAAAAN+We5aleeRaGLglFzLRaASy5WpVEAVBLnR4dAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAACBpAAAAAAAAAAAAAAAAEXPFBumfVkgPwKlTwMWLz/O9XgwIAVBLnR4dAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAACBpAAAAAAAAAAAAAAAAMN22JLosQW9cS0G7FFitfMc6UnDMAVBLnR4dAAAAAAAVFJFRQAAAAYALTEgMAq9lFjV1Yzt+4sjdF8BYsI6qfG9JQ==",
            ".git/objects/37/fc9cf0bcddb3ed16d36dc3042f164194602db9": "eAGVzk0KAjEMQGHXPUX3gqRtOhlBxAN4ibRNnML8Uap4fMUbuH3wwcvbstRuPeChNxFbVETh7FgHyQRK+i0eNIYUPYbEqJzHTGbnJmu3USMWF8SnMaADP2Au4tWPGCmxChKUIag3/OzT1uydk73MnG7y5mWf5VTXF8+1XK2jM40hApA9Ogdg8m+ty1/ItPqYuvkAmrVAZw==",
            ".git/objects/45/cf141ba67d59203f02a54f03162f3fcef57830": "eAFLyslPUjBlyElNK+ECABlXA6o=",
            ".git/objects/5f/54d13e2b83410264cde2f28457bafe470d63f2": "eAGVzU0KwjAQQGHXOcXsBZlkzB+I9ABeYpJMMZDYUmPx+Io3cPc2Hy8vvdcB2trD2EQglIhYsptJiEwwZ6cpmCjkMX47uZldYI+KX+O+bHDjBJfGaZI397XJqT52brVcQfvoA1lED0etEVX+rYb8hVTip6gP3MgwPg==",
            ".git/objects/7a/f0ac6369dd3833bbaa00fb696ef04955e46c7c": "eAErKUpNVTA2ZjA0MDAzMVFw1CupKGG4KVPzifOf/nXR1z2XmOt/3tNxOj4PABnyEE8=",
            ".git/objects/7d/e430ad3aee1ceb4c88d670d95d3461c6f0889c": "eAErKUpNVTA2ZjA0MDAzMVFw1CupKGFwPS8ivaw2UsGeaak/s5i+/bmvFQYA7noMWw==",
            ".git/objects/8d/900dc6f3e332824613829e3709461b6fa68a70": "eAErKUpNVTA2ZjA0MDAzMVFw1CupKGG4P6162tLKJ1ESO1TFjS5msGx6mhUKABUyDwg=",
            ".git/objects/c3/76d892e8b105bd712d06ec5162b5f31ce949c3": "eAFLyslPUjBjKMpMzyjhAgAd/wQe",
            ".git/objects/d9/1c7cf209fe2fd715eb8cd2037ff9de2c42c79e": "eAFLyslPUjCxYLCBAAUPV0cXrpzUtBIuWwjgKspMzyjhsoMAhbTUxJLSolQuAKWhD2Y=",
            ".git/objects/df/967b96a579e45a18b8251732d16804b2e56a55": "eAFLyslPUjBlSEosTuUCABkeA5o=",
            ".git/objects/df/eef091af6ec70f7fdfe20f53b5243ba4fac8c7": "eAErKUpNVTA2ZjA0MDAzMVFw1CupKGE4XHZj0ouNrHsLddneBCZt/Szz0vMwAB33EE8=",
            ".git/objects/e5/dcc0f13dbff023748661c603c9ef1f406f0e0d": "eAGVzt0JwjAQAGCfM0XeBbnkLj8FEQdwiUvugoW0lhLF8RU3cIAPvvpYlnlYD3gYu6pNooTAgqzqqhaqOUtMIFMQpOhqbJDzVM3Gu67DhhZIHKovGcmBj1RFffOZQirclL40YvOGn+P+2O2Niz13Lld987J1Pc3ri/ssF+vSlDIGgGSPzgGY+qsN/QuZrm2YD7fAPwo=",
            ".git/refs/heads/feature": "MzdmYzljZjBiY2RkYjNlZDE2ZDM2ZGMzMDQyZjE2NDE5NDYwMmRiOQo=",
            ".git/refs/heads/main": "ZTVkY2MwZjEzZGJmZjAyMzc0ODY2MWM2MDNjOWVmMWY0MDZmMGUwZAo=",
            "A.txt": "PDw8PDw8PCBIRUFECmxlZnQKPT09PT09PQpyaWdodAo+Pj4+Pj4+IGZlYXR1cmUK",

        ]
        // swiftlint:enable line_length
        for (name, value) in files {
            let url = repo.appendingPathComponent(name)
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try #require(Data(base64Encoded: value)).write(to: url)
        }
        if !keepMergeHead { try FileManager.default.removeItem(at: repo.appendingPathComponent(".git/MERGE_HEAD")) }
        let git = GitService()
        let state = AppState()
        state.selectedWorktree = Worktree(path: repo.path, branch: "main", isMain: true)
        await state.refreshDiff()
        #expect(state.errorMessage == nil)
        #expect(state.diffFiles.contains { $0.path == "A.txt" && $0.status == .conflicted })
        #expect(state.commitUnavailableReason?.localizedCaseInsensitiveContains("conflict") == true)
        state.openCommitSheet()
        #expect(!state.showCommitSheet)
        await #expect(throws: GitService.GitError.self) {
            try await git.commitSnapshot(worktreePath: repo.path)
        }
        for path in [".git/refs/heads/main", ".git/config", ".git/index", "A.txt"] {
            let original = try #require(files[path])
            #expect(try Data(contentsOf: repo.appendingPathComponent(path)).base64EncodedString() == original)
        }
    }
}
