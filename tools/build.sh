#!/bin/bash
# Builds the apps from the files tools/convert.py made.
#
#   tools/build.sh mac       builds build/RE2Metal.app
#   tools/build.sh iphone    opens the project in Xcode, ready to run on your iPhone
#   tools/build.sh iphone <udid>   builds for a connected iPhone or iPad and installs there, without
#                            opening Xcode. "xcrun xctrace list devices" shows the UDID behind each name.
#                            The team is TEAM or the one in app/Local.xcconfig; APP_ID changes the bundle identifier.
#   tools/build.sh cli       builds build/re2cli, the test runner
#   tools/build.sh builder   builds build/RE2Metal Builder.app, which does all of this in a window
set -euo pipefail
cd "$(dirname "$0")/.."

fail() { echo "error: $*" >&2; exit 1; }
need() { command -v "$1" > /dev/null || fail "$1 is not installed. Install it with: brew install ${2:-$1}"; }

what="${1:-}"
case "$what" in mac|iphone|cli|builder) ;; *) sed -n '2,11s/^# \{0,1\}//p' "$0"; exit 2 ;; esac
[ "$(uname -m)" = arm64 ] || fail "this needs a Mac with Apple silicon"
xcodebuild -version > /dev/null 2>&1 || fail "Xcode is not set up. Install Xcode 27 or later and open it once."

# xcode <log> <arguments...>: builds, and on failure shows what went wrong.
xcode() {
    local log="$1"; shift
    mkdir -p build
    if ! xcodebuild "$@" build > "$log" 2>&1; then
        grep -E "error: |^ld: " "$log" | sort -u | head -20 >&2 || true
        fail "the build failed; the whole log is in $log"
    fi
}

if [ "$what" = builder ]; then
    echo "==> Building RE2Metal Builder"
    xcode build/builder.log -project "builder/RE2Metal Builder.xcodeproj" -scheme "RE2Metal Builder" -configuration Release \
        -derivedDataPath build/xcbuilder -destination "generic/platform=macOS"
    rm -rf "build/RE2Metal Builder.app"
    ditto "build/xcbuilder/Build/Products/Release/RE2Metal Builder.app" "build/RE2Metal Builder.app"
    echo 'Done: build/RE2Metal Builder.app. Start it with: open "build/RE2Metal Builder.app"'
    exit
fi

[ -f GameData/LeonU.exe ] && [ -d generated/leon ] && [ -d generated/claire ] || fail "convert your copy of the game first: tools/convert.py"
[ -f GameData/Launcher/items.png ] || python3 tools/convert.py --only-art

if [ "$what" = cli ]; then
    need cmake; need ninja
    cmake -S . -B build -G Ninja > /dev/null
    exec ninja -C build re2cli
fi

need xcodegen
(cd app && xcodegen generate --quiet)

if [ "$what" = iphone ] && [ -n "${2:-}" ]; then
    settings=()
    [ -z "${TEAM:-}" ] || settings+=("DEVELOPMENT_TEAM=$TEAM")
    [ -z "${APP_ID:-}" ] || settings+=("BUNDLE_ID=$APP_ID")
    echo "==> Building the iPhone app"
    # Signing needs a certificate and a profile for this device; Xcode makes them if they are missing.
    xcode build/iphone.log -project app/RE2Metal.xcodeproj -scheme "RE2Metal iPhone" -configuration Release \
        -derivedDataPath build/xcode-iphone -destination "id=$2" -allowProvisioningUpdates -allowProvisioningDeviceRegistration \
        ${settings[@]+"${settings[@]}"}
    echo "==> Installing on the device"
    xcrun devicectl device install app --device "$2" build/xcode-iphone/Build/Products/Release-iphoneos/RE2Metal.app > build/install.log 2>&1 \
        || { grep -iE "error|reason" build/install.log | head -8 >&2 || true; fail "the app could not be installed; the whole log is in build/install.log"; }
    echo "Done: RE2Metal is on the device."
    exit
fi

if [ "$what" = iphone ]; then
    open app/RE2Metal.xcodeproj
    cat <<'TEXT'
In Xcode:
  1. Choose the scheme "RE2Metal iPhone" and your iPhone at the top of the window.
  2. Under Signing & Capabilities, choose your team. A free Apple account will do.
  3. Press Run.
To keep your team for next time, put it in app/Local.xcconfig (see app/Config.xcconfig).
TEXT
    exit
fi

echo "==> Building the Mac app"
xcode build/mac.log -project app/RE2Metal.xcodeproj -scheme "RE2Metal Mac" -configuration Release \
    -derivedDataPath build/xcode -destination "generic/platform=macOS"
rm -rf build/RE2Metal.app
ditto build/xcode/Build/Products/Release/RE2Metal.app build/RE2Metal.app
echo "Done: build/RE2Metal.app. Drag it to Applications, or start it with: open build/RE2Metal.app"
