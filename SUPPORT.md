# Support

[Report a bug](https://github.com/AdrianPrice/Nitpick/issues/new?template=bug_report.md) or [ask a question](https://github.com/AdrianPrice/Nitpick/issues/new?labels=question). For a [feature request](https://github.com/AdrianPrice/Nitpick/issues/new?labels=enhancement), describe what you are trying to do and where you get stuck.

GitHub issues are public. Use a small example repository with invented content. Remove private paths, code, emails and credentials from logs or screenshots. Saved review JSON can contain all of these.

## Common problems

- **An older review is unavailable.** Use **Show in Finder** to inspect the preserved file. If you have unsaved edits, choose **Export Review…** and save a separate copy before closing the window. See [storage and recovery](PRIVACY.md).
- **A branch comparison is out of date.** Fetch any remote updates with Git, then select the base again under **Compare branch…**.
- **Ignored files appear.** Check **Nitpick → Settings → Global Gitignore**. Reselect the file if it moved.
- **Commit is unavailable.** Read the reason in Nitpick and inspect `git status`. Use Git to finish any pending operation or deal with staged changes. [Local commit requirements](README.md#optional-local-commits) explain the other checks.
