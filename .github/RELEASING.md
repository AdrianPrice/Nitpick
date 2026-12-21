# Mac App Store releases

The [Mac App Store workflow](https://github.com/AdrianPrice/Nitpick/actions/workflows/app-store.yml)
checks pushes to `main` against GitHub's merged PRs. It queues a release only
when the pushed commit matches the PR's merge commit on `main`, including
merges from forks. Apple releases the update automatically after approval.

## Before merging

- Write a short, customer-facing summary for **What's New**. For a GitHub merge
  commit, the workflow uses the first line of the merge message body (normally the PR
  title). If empty, it uses the last commit subject from the PR. For squash or rebase
  merges, it uses the final commit subject. A trailing PR number is stripped.
- English regional listings use that summary automatically. For each other
  listing in App Store Connect, add customer copy to
  [release_notes.json](scripts/release_notes.json) under the exact summary
  and locale code, such as `fr-FR`. An explicit regional entry also overrides
  English. Each value must contain 1–4,000 characters. Review the text with the
  PR and leave entries for queued releases in place.
- Review changes to workflows, release scripts, package pins and build settings
  carefully. Only trusted changes should reach `main`.
- The release archive declares no non-exempt encryption. Reassess this declaration
  before merging changes that affect encryption.

## How it works

1. The oldest merged PR with the `app-store-queued` label goes first. If a previous
   version is in review, the label stays in place. The schedule checks every three
   hours. Removing the label before processing takes a PR out of the queue.
2. The workflow reads the latest macOS version of [Nitpick in App Store Connect](https://appstoreconnect.apple.com/apps/6763750494/distribution)
   and increments the patch number. The build number counts first-parent commits
   through the merge on `main`, so retries use the same number. Avoid rewriting
   main history or uploading competing builds manually.
3. A runner without Apple credentials archives the exact merged commit for Apple
   silicon and Intel. A separate GitHub-hosted macOS runner uses Xcode cloud
   signing to sign and upload it. No developer Mac is needed.
4. Once the exact build is valid, a fresh runner sets What's New, submits the
   version for review and removes the queue label. It never cancels a review.
   If Apple rejects a version or an unrelated draft exists, resolve it in App
   Store Connect before the next attempt. Check the failed job for details.

## Credentials and verification

Keep both GitHub [environments](https://github.com/AdrianPrice/Nitpick/settings/environments)
restricted to the branch `main`. Use separate App Store Connect team keys.

- `app-store` uses App Manager access for version checks and review submission.
- `app-store-signing` is used only for the upload job. Its key needs access to
  [cloud-managed distribution certificates](https://developer.apple.com/help/account/certificates/cloud-managed-certificates/)
  and provisioning for the Mac app and installer. A key that can read app
  versions may still fail at signing.

[Apple team keys](https://developer.apple.com/help/app-store-connect/get-started/app-store-connect-api/)
cover all apps on the team. Keep the private keys out of Git, logs and chat.
Restrict write access to `main`, especially changes to workflows and signing code.

Set these three secrets in **each** environment using its own key ID and
private key. Both keys use the same team issuer ID. The first two commands
prompt for the IDs. Replace the filename in the third with the downloaded key.

```sh
environment=app-store-signing # use app-store for the App Manager key
gh secret set ASC_KEY_ID --repo AdrianPrice/Nitpick --env "$environment"
gh secret set ASC_ISSUER_ID --repo AdrianPrice/Nitpick --env "$environment"
gh secret set ASC_PRIVATE_KEY --repo AdrianPrice/Nitpick --env "$environment" < "$HOME/Downloads/AuthKey_YOURKEYID.p8"
```

Choose **Run workflow** on `main` to check read access and build an archive.
Uncheck **Also build and verify the macOS archive** for a quick connection check.
These manual checks never queue, sign, upload or submit a version. Signing and
submission permissions can only be confirmed during a real release.

## Retry a release

Check the merged PR for the `app-store-queued` label. If the original trigger
failed before queuing the PR, add that label to the merged PR first. To process
the oldest queued merge immediately, run the command below. This can upload a
build and submit it to Apple. It uses the same queue and version checks as the
scheduled workflow and accepts no commit or version override.
If Apple already has that version and build, a fresh run skips signing and
resumes processing. Rerunning only a failed job reuses the original plan.

```sh
gh api -X POST repos/AdrianPrice/Nitpick/dispatches -f event_type=retry-app-store-queue
```

## Missing localized notes

The submit job checks every locale before it writes any What's New text.
A missing or invalid translation leaves the uploaded build and its draft
available for retry. The PR stays queued. Add or correct the translation on
`main` under the **original queued summary**, keeping its exact punctuation.
The next queue attempt reads the corrected catalog from the latest workflow
checkout and retries the original build. A new PR merged to `main` also queues
its own release, so account for that when preparing the correction. A draft
already ready for review keeps the notes previously set on it.

## Offline tests

Run the offline release tests with `ruby .github/scripts/app_store_test.rb`.

## Quality checks and temporary holds

Pull requests run the Swift unit suite and the offline Ruby release tests on
macOS without App Store credentials. Before archiving or resuming an upload,
the same checks must pass on the exact queued merge SHA. The checks use the
versions in Package.resolved. Keep both Git forks pinned until linked worktree
and reftable coverage passes against a replacement.

Set the repository Actions variable `NITPICK_RELEASE_HOLD` to `true` before
merging to pause automatic planning of new releases. This leaves merged PRs
queued and does not stop jobs already running. Manual read-only checks are
still available. Remove the variable to resume on the next scheduled run, or
trigger the existing retry event. Check the queue first because every
labelled PR will be processed individually.
