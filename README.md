# Nitpick

Review a local Git diff on macOS, leave comments on specific lines, then copy a Markdown prompt into your coding agent. Return after the edits to see which requests still need attention.

![macOS 26 or later](https://img.shields.io/badge/macOS-26%2B-blue)
![Swift 5 language mode](https://img.shields.io/badge/Swift_language_mode-5-orange)
[![MIT license](https://img.shields.io/badge/license-MIT-green)](LICENSE)

![Reviewing a local diff and composing feedback in Nitpick](Assets/demo.gif)

## Your first review

1. Press **⌘O** and choose a Git checkout. If it has multiple worktrees, choose one that Nitpick can access.
2. Pick **Uncommitted**, a recent commit or **Compare branch…**. Open a changed file in the unified or side-by-side view.
3. Click a line or drag across lines in one hunk on the same side. Type your comment and press **Return** to save. Use **Shift-Return** for another paragraph. An unfinished draft stays in the window when you refresh or switch layouts.
4. Use **Mark Reviewed** to track progress. A file that changes after review needs another look.
5. Open **Review & Copy**. Choose the requests to include and check the exact text. You can share nearby lines, just the selection, or no code. Copy the prompt and paste it into the tool you choose.

Nitpick runs locally without an account. It remembers comments, code excerpts and progress for the checkout and branch. It never submits a prompt to an agent. Read about [local storage, clipboard access and deletion](PRIVACY.md).

### Choosing the comparison

| Target | What you see |
|---|---|
| Uncommitted | Local changes, including untracked files. |
| Recent commit | Changes since its first parent. The initial commit is compared with an empty tree. |
| Compare branch… | Committed changes from the common ancestor of the chosen branch and the current checkout to the checkout’s HEAD. |

Branch comparisons use local references, including remote-tracking branches already on disk. Fetch updates with Git first if needed. Nitpick pins the comparison to its two commits. Choose the base again to include newer commits.

Under **Nitpick → Settings → Global Gitignore**, choose your global ignore file to let the sandbox read it. Nitpick rereads it on refresh. **Remove** leaves the file intact.

### Example prompt

With **Selected lines** and a custom **Prompt Preamble** in Settings, a single request looks like this.

````markdown
Make the requested change and test the empty case.

Repository: Reader
Branch: fix/empty-list
Files with feedback: 1 | Requests: 1

# Uncommitted changes against b461f3de83897a3b220a79c2a48bb90a5c12f702

## "Sources/Reader.swift"

### Request A179C304 · new line 12
Return nil when the list is empty.

Source excerpt (> marks selection)
```
>+ return titles[0]
```
````

### Revisit the feedback

Refresh with **⌘R** after the code changes. Check the saved excerpt against the current diff. Resolve a request once you verify the fix, reopen it if needed, or reattach it to the right lines if the code moved. A missing excerpt can also mean a file left the diff.

Quick copy includes open comments that still match the current target. Changed or missing selections stay available to inspect. **Review & Copy** lets you leave out a request or deliberately include feedback from another commit. **Copied** means that version of the comment reached the clipboard. You decide what to send or resolve.

## Optional local commits

In **Nitpick → Settings → Git Identity**, enter a name and email. From **Uncommitted**, open the commit sheet, select whole files, enter a message and check the file count and identity before confirming. No files start selected.

Nitpick validates the checkout and prepares a separate Git index. It writes a local commit with that identity, advances the branch and updates the index. It leaves your Git identity settings alone and never pushes. If the checkout changes, refresh and review the selection again.

Use Git for partial staging, conflicts, unfinished Git operations, detached HEAD, symbolic branch aliases or unsupported files. If an untracked file exceeds 1 MiB, Nitpick skips the preview and pauses committing in that checkout until you handle the file with Git or ignore it. Existing staged changes block a Nitpick commit. Linked reftable worktrees are review-only because libgit2 2.0 can write their HEAD reflog to the main checkout. If the app reports that a commit succeeded but the index update failed, check `git log -1` and `git status` before retrying.

## Keyboard shortcuts

| Shortcut | Action |
|---|---|
| ⌘O | Open a repository |
| ⌘R | Refresh the diff |
| ⌘\\ | Toggle unified and side-by-side layouts |
| ↑ or ↓ in a focused diff | Move between lines |
| Shift + ↑ or ↓ | Extend the selection |
| Return in the diff | Comment on the selection |
| ⌘] or ⌘[ | Jump to the next or previous comment |
| ⇧⌘U | Go to the next unreviewed file |
| ⇧⌘P | Review & Copy |
| ⇧⌘C | Copy the current review with nearby lines |

## Build and test

Open `Nitpick.xcodeproj` in Xcode 26 or later on macOS 26 or later. Let Swift Package Manager resolve the pinned packages, choose the Nitpick scheme and press **⌘R**.

The app uses SwiftUI, HighlighterSwift and Git libraries directly. The [SwiftGitX fork](https://github.com/michaelloo/SwiftGitX/commit/346fcd6d98542a5c6858b2f07d352380e7ba6336) adapts the wrapper to libgit2 2.0. The [libgit2 fork](https://github.com/michaelloo/libgit2/commit/c60ca30b0bf7289ad5e0e7ca19cda39a98296dbb) packages that version for Swift Package Manager, including reftable support. Keep [Package.resolved](Nitpick.xcodeproj/project.xcworkspace/xcshareddata/swiftpm/Package.resolved) under version control. Run the Git fixtures, including linked worktree tests, before updating either dependency.

Run the same unit tests and offline release checks as [CI](.github/workflows/checks.yml) from the repository root.

```sh
ruby .github/scripts/app_store_test.rb
xcodebuild test -project Nitpick.xcodeproj -scheme Nitpick \
  -destination "platform=macOS,arch=$(uname -m)" \
  -onlyUsePackageVersionsFromResolvedFile -only-testing:NitpickTests \
  CODE_SIGN_STYLE=Automatic CODE_SIGN_IDENTITY=- AD_HOC_CODE_SIGNING_ALLOWED=YES
```

CI also runs the UI smoke test. Add `-only-testing:NitpickUITests/ReviewSmokeTests` to the Xcode command to run it in a GUI session with UI automation enabled. It uses a temporary checkout and separate review storage.

See [release instructions](.github/RELEASING.md) before merging to `main`. The workflow queues each merged PR for Mac App Store submission.

[Support and bug reports](SUPPORT.md) · [Privacy](PRIVACY.md) · [MIT license](LICENSE)
