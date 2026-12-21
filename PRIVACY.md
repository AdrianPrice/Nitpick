# Nitpick privacy policy

Updated December 21, 2026

Nitpick reviews Git repositories on your Mac. You can use it without an account. Nitpick has no analytics or advertising services. It does not send your code, prompts or usage data to the developer or to an AI service.

## Repository access

The macOS sandbox gives Nitpick read and write access to folders or files you select. Nitpick reads Git history, file status, diffs and working files in accessible checkouts. It uses local branch references and never fetches or pushes.

When you confirm a commit, Nitpick prepares the selected file changes in a separate index, writes Git objects, advances the local branch and updates the checkout’s index. The name and email shown in the commit sheet become part of the commit. Nitpick leaves the repository’s Git identity configuration unchanged. Sharing that commit later also shares the identity and message.

Git updates to the branch and index happen separately. If the app reports that the branch advanced but the index update failed, inspect `git log -1` and `git status` before retrying. An unsuccessful attempt can leave unreferenced objects in the repository.

## What Nitpick saves

| Where | Contents |
|---|---|
| Review JSON in Application Support | Checkout path, identifiers for the working directory and Git directory, branch, file paths, review progress and file fingerprints, comments, selected code and nearby lines, resolution status, and the time and version last copied. Depending on the review, this can include branch references, commit IDs, author names, dates and commit messages. |
| macOS preferences | Prompt preamble, Git name and email, and the last repository bookmark or path. Security-scoped bookmarks can restore access to the last repository and an optional global Git ignore file. |
| App-specific Git configuration | The selected ignore file’s path, so the Git library can apply it inside the sandbox. |
| Review exports | A separate JSON copy at the location you choose when exporting a review. |

Review files can contain sensitive source code, even if you select **No code** when copying a prompt. That option controls which excerpts appear on the clipboard. File names, comments and revision details may still be present. Unfinished drafts stay in memory and can be lost when you close the window.

## What you choose to share

**Copy** places the prompt on the macOS clipboard. Other apps or devices may read or retain it depending on your clipboard tools and system settings. Check the preview before sharing. When you paste into another service, its own privacy practices apply. Your backup or sync software may also copy files, including exported reviews.

## Inspect, recover or remove data

Nitpick keeps reviews until you remove them. Resolving a comment or copying a prompt keeps the saved review available for later.

- **Current review.** Use the review list to inspect comments. Choose **Review Options → Forget This Review** to remove saved notes and progress across targets for the current checkout and branch.
- **All saved reviews.** Use **Nitpick → Settings → Delete All Saved Reviews**. This includes older and unreadable review files. Export anything you want to keep first.
- **Other or older reviews.** Choose **Review → Show Saved Reviews in Finder** to inspect individual files. Before deleting files manually, quit Nitpick. In Finder, choose **Go → Go to Folder…** and open `~/Library/Containers/com.adrianprice.Nitpick/Data/Library/Application Support/Nitpick/`. Review files are named `review-*.json`. Older versions used `comments-*.json`. Remove the files you no longer want, including both sets to clear all saved reviews. For builds outside the sandbox, look under `~/Library/Application Support/Nitpick/`.
- **Unreadable or ambiguous reviews.** If a warning appears, choose **Show in Finder** when available. An older filename may match more than one checkout, so Nitpick keeps that file separate. Inspect a copy privately. Use **Export Review…** to save any edits held in memory to a new file before closing the window. After addressing the storage problem, choose **Retry**.
- **Remembered access and settings.** Choose **Review → Forget Last Repository** to remove its saved bookmark or path. Under **Nitpick → Settings**, remove the global Gitignore selection, clear your Git name and email, or reset the prompt preamble. Removing access leaves the original repository and ignore file intact.
- **Separate copies.** Remove any exported files, backups or clipboard history separately. Clearing app data leaves existing Git commits intact.

For questions, [contact the project on GitHub](SUPPORT.md). Please keep private information out of public issues.
