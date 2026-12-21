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
   silicon and Intel. A separate runner uses Xcode cloud signing to upload it.
4. Once the exact build is valid, the workflow sets What's New, submits the
   version for review and removes the queue label. It never cancels a review.
   If Apple rejects a version or an unrelated draft exists, resolve it in App
   Store Connect before the next attempt. Check the failed job for details.

## Credentials and verification

In GitHub's [environments](https://github.com/AdrianPrice/Nitpick/settings/environments),
keep `app-store` restricted to the branch `main`. Use a dedicated App Store Connect
team key with App Manager access and cloud distribution signing permission.
[Apple team keys](https://developer.apple.com/help/app-store-connect/get-started/app-store-connect-api/)
can access other apps on the team. Keep the private key out of Git, logs and chat.

Set these three environment secrets. The first two commands prompt for each ID.
Replace the filename in the third with your downloaded key.

```sh
gh secret set ASC_KEY_ID --repo AdrianPrice/Nitpick --env app-store
gh secret set ASC_ISSUER_ID --repo AdrianPrice/Nitpick --env app-store
gh secret set ASC_PRIVATE_KEY --repo AdrianPrice/Nitpick --env app-store < "$HOME/Downloads/AuthKey_YOURKEYID.p8"
```

Choose **Run workflow** on `main` to check read access and build an archive.
Uncheck **Also build and verify the macOS archive** for a quick connection check.
These manual checks never queue, upload or submit a version. Signing and submission
permissions can only be confirmed during a real release.

## Retry a release

Check the merged PR for the `app-store-queued` label. If the original trigger
failed before queuing the PR, add that label to the merged PR first. To process
the oldest queued merge immediately, run the command below. This can upload a
build and submit it to Apple. It uses the same queue and version checks as the
scheduled workflow and accepts no commit or version override.

```sh
gh api -X POST repos/AdrianPrice/Nitpick/dispatches -f event_type=retry-app-store-queue
```

### Recover from a cloud signing permission error

Apple can allow version checks while denying distribution signing. For unattended
releases, check the `app-store` team key's [cloud signing access](https://developer.apple.com/help/account/certificates/cloud-managed-certificates/).
If the exact build already appears in App Store Connect, skip the upload below.

To recover a single release, sign in to Xcode on a Mac with distribution access
for team `S462J4M5ZT`. Verify the failed **Mac App Store** run came from this
repository's `main` branch, the archive job succeeded and the artifact name
matches the queued PR's full merge SHA. The archive expires after one day.
From a trusted checkout of `main`, set `RUN_ID`, `MERGE_SHA`, `VERSION` and
`BUILD_NUMBER` from that run. This command allows Xcode to update provisioning
and upload the verified build using your signed-in account.

```sh
dir=$(mktemp -d) &&
gh run download "${RUN_ID:?}" --repo AdrianPrice/Nitpick \
  --name "nitpick-${MERGE_SHA:?}" --dir "$dir" &&
RUNNER_TEMP="$dir" VERSION="${VERSION:?}" BUILD_NUMBER="${BUILD_NUMBER:?}" \
  .github/scripts/upload.sh --xcode-account
```

Once that version and build appear in App Store Connect, use the queue retry
command above. A fresh run checks Apple's records again, skips signing and waits
for processing before creating the version and submitting it for review. Avoid
rerunning only the failed job, which reuses the original upload plan.

## Offline tests

Run the offline release tests with `ruby .github/scripts/app_store_test.rb`.
