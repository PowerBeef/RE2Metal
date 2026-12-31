#!/bin/bash
# Makes the download of RE2Metal Builder for a GitHub release: build/release/RE2Metal-Builder.zip
#
#   tools/release.sh
#
# For the project's maintainer. It signs with the Developer ID certificate in the keychain and has Apple
# notarize the app, through the account that is signed in to Xcode. TEAM chooses the team if there are several.
# The version is MARKETING_VERSION in the Builder's project; app/project.yml has the one of the games.
set -euo pipefail
cd "$(dirname "$0")/.."
fail() { echo "error: $*" >&2; exit 1; }

team="${TEAM:-$(security find-identity -v -p codesigning | sed -nE 's/.*"Developer ID Application: .*\(([A-Z0-9]{10})\)"/\1/p' | head -1)}"
[ -n "$team" ] || fail "there is no Developer ID Application certificate in the keychain"
[ -z "$(git status --porcelain --untracked-files=all -- app config runtime shaders tools builder LICENSE README.md)" ] \
    || echo "warning: there are changes that are not committed; they go into the app" >&2

out=build/release; archive="$out/Builder.xcarchive"; app="$out/app/RE2Metal Builder.app"; zip="$out/RE2Metal-Builder.zip"
rm -rf "$out"; mkdir -p "$out"
echo "==> Building and signing"
xcodebuild archive -project "builder/RE2Metal Builder.xcodeproj" -scheme "RE2Metal Builder" -destination "generic/platform=macOS" \
    -derivedDataPath build/xcbuilder -archivePath "$archive" CODE_SIGN_STYLE=Manual CODE_SIGN_IDENTITY="Developer ID Application" \
    DEVELOPMENT_TEAM="$team" > "$out/archive.log" 2>&1 || { grep -E "error: " "$out/archive.log" | sort -u >&2; fail "see $out/archive.log"; }

echo "==> Sending it to Apple for notarization"
cat > "$out/options.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<plist version="1.0"><dict>
<key>method</key><string>developer-id</string>
<key>destination</key><string>upload</string>
<key>signingStyle</key><string>manual</string>
<key>signingCertificate</key><string>Developer ID Application</string>
<key>teamID</key><string>$team</string>
</dict></plist>
PLIST
xcodebuild -exportArchive -archivePath "$archive" -exportPath "$out/upload" -exportOptionsPlist "$out/options.plist" > "$out/upload.log" 2>&1 \
    || { grep -E "error: " "$out/upload.log" | sort -u >&2; fail "see $out/upload.log"; }

echo "==> Waiting for Apple"
for _ in $(seq 60); do
    xcodebuild -exportNotarizedApp -archivePath "$archive" -exportPath "$out/app" > "$out/notarized.log" 2>&1 && break
    sleep 15
done
[ -d "$app" ] || fail "Apple has not approved it yet; see $out/notarized.log"
for try in 1 2 3 4 5; do # it asks Apple's servers, which do not always answer
    xcrun stapler validate -q "$app" && break
    [ "$try" -lt 5 ] || fail "the notarization ticket could not be checked: xcrun stapler validate \"$app\""
    sleep 5
done
spctl --assess --type execute "$app" || fail "macOS would refuse to open it"
ditto -c -k --keepParent "$app" "$zip"
echo "Done: $zip, $(du -h "$zip" | cut -f1 | xargs), version $(defaults read "$PWD/$app/Contents/Info.plist" CFBundleShortVersionString)"
