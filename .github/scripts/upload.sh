#!/bin/bash
set -euo pipefail
umask 077

: "${RUNNER_TEMP:?}" "${VERSION:?}" "${BUILD_NUMBER:?}" "${ASC_KEY_ID:?}" "${ASC_ISSUER_ID:?}"
private_key=${ASC_PRIVATE_KEY:?}
unset ASC_PRIVATE_KEY

work=$(mktemp -d "$RUNNER_TEMP/upload.XXXXXX")
ditto -x -k "$RUNNER_TEMP/Nitpick.xcarchive.zip" "$work"
archive="$work/Nitpick.xcarchive"
app="$archive/Products/Applications/Nitpick.app"
info="$app/Contents/Info.plist"
codesign --verify --deep --strict "$app"
if [[ $(plutil -extract CFBundleIdentifier raw "$info") != com.adrianprice.Nitpick ||
      $(plutil -extract CFBundleShortVersionString raw "$info") != "$VERSION" ||
      $(plutil -extract CFBundleVersion raw "$info") != "$BUILD_NUMBER" ]]; then
  echo "Archive does not match Nitpick $VERSION ($BUILD_NUMBER)." >&2
  exit 1
fi

options="$work/ExportOptions.plist"
plutil -create xml1 "$options"
plutil -insert method -string app-store-connect "$options"
plutil -insert destination -string upload "$options"
plutil -insert signingStyle -string automatic "$options"
plutil -insert teamID -string S462J4M5ZT "$options"
plutil -insert manageAppVersionAndBuildNumber -bool NO "$options"

# Xcode cloud-signs the app and installer during export.
key="$work/AuthKey.p8"
trap 'rm -f "$key"' EXIT
printf '%s\n' "$private_key" > "$key"
unset private_key

# The key and its directory are already private (0600 and 0700). Xcode must
# create package contents that standard users can read after installation.
umask 022
xcodebuild -exportArchive -archivePath "$archive" -exportOptionsPlist "$options" \
  -exportPath "$work/export" -allowProvisioningUpdates \
  -authenticationKeyPath "$key" -authenticationKeyID "$ASC_KEY_ID" \
  -authenticationKeyIssuerID "$ASC_ISSUER_ID"
