#!/bin/bash
set -euo pipefail

: "${RUNNER_TEMP:?}" "${VERSION:?}" "${BUILD_NUMBER:?}"
archive="$RUNNER_TEMP/Nitpick.xcarchive"

# Sign ad hoc here to preserve entitlements without exposing credentials to the build.
xcodebuild archive -project Nitpick.xcodeproj -scheme Nitpick -configuration Release \
  -destination 'generic/platform=macOS' -archivePath "$archive" \
  -derivedDataPath "$RUNNER_TEMP/DerivedData" -onlyUsePackageVersionsFromResolvedFile \
  CODE_SIGN_STYLE=Automatic CODE_SIGN_IDENTITY=- AD_HOC_CODE_SIGNING_ALLOWED=YES \
  ONLY_ACTIVE_ARCH=NO 'ARCHS=arm64 x86_64' \
  MARKETING_VERSION="$VERSION" CURRENT_PROJECT_VERSION="$BUILD_NUMBER" \
  INFOPLIST_KEY_ITSAppUsesNonExemptEncryption=NO

app="$archive/Products/Applications/Nitpick.app"
info="$app/Contents/Info.plist"
codesign --verify --deep --strict "$app"
for arch in arm64 x86_64; do
  lipo "$app/Contents/MacOS/Nitpick" -verify_arch "$arch"
done
entitlements="$RUNNER_TEMP/Nitpick.entitlements"
codesign -d --entitlements - --xml "$app" > "$entitlements"
if [[ $(/usr/libexec/PlistBuddy -c 'Print :com.apple.security.app-sandbox' "$entitlements") != true ||
      $(plutil -extract CFBundleIdentifier raw "$info") != com.adrianprice.Nitpick ||
      $(plutil -extract CFBundleShortVersionString raw "$info") != "$VERSION" ||
      $(plutil -extract CFBundleVersion raw "$info") != "$BUILD_NUMBER" ||
      $(plutil -extract ITSAppUsesNonExemptEncryption raw -expect bool "$info") != false ]]; then
  echo "Unexpected bundle metadata or entitlements for Nitpick $VERSION ($BUILD_NUMBER)." >&2
  exit 1
fi

ditto -c -k --keepParent "$archive" "$archive.zip"
