#!/bin/bash
# Build phase: puts the project's own files into the app, which builds from them on the player's Mac.
# Only what is named here goes in. Nothing made from the game may, so the list has no exceptions.
set -euo pipefail
to="$TARGET_BUILD_DIR/$UNLOCALIZED_RESOURCES_FOLDER_PATH/Project"
mkdir -p "$to"
cd "$SRCROOT/.."
rsync -a --delete --delete-excluded --exclude=.DS_Store --exclude=__pycache__ --exclude='*.xcodeproj' --exclude=Generated --exclude=Local.xcconfig \
    app config runtime shaders tools LICENSE README.md "$to/"
if find "$to" \( -iname '*.exe' -o -iname '*.dll' -o -iname '*.bin' -o -iname '*.adt' -o -iname '*.tim' \) | grep .; then
    echo "error: files of the game must not go into the app" >&2; exit 1
fi
