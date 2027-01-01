#!/bin/bash
# Renders the README's pictures from artwork.html with Google Chrome, which does not have to be running.
#   docs/artwork/render.sh                               all drawings
#   docs/artwork/render.sh device|window <picture> <name>  frames a screenshot: docs/images/screen-<name>.webp
#                                                        (device: iPhone, 2622 x 1206; window: the Mac app at 4:3, 1840 x 1380)
set -euo pipefail
cd "$(dirname "$0")"
chrome="/Applications/Google Chrome.app/Contents/MacOS/Google Chrome"; profile="$(mktemp -d)"
trap 'rm -rf "$profile" night.jpg dawn.jpg shot.png' EXIT
[ $# = 0 ] || { source="$2"; [[ "$source" = /* ]] || source="$OLDPWD/$source"; }
for time in Night/night Dawn/dawn; do
    sips -s format jpeg -s formatOptions 90 "../../builder/Resources/Assets.xcassets/${time/\//.imageset/}.heic" --out "${time#*/}.jpg" > /dev/null
done
shoot() { # name width height scale
    "$chrome" --headless=new --user-data-dir="$profile/$1" --hide-scrollbars --force-device-scale-factor="${4:-2}" --default-background-color=00000000 \
        --allow-file-access-from-files --window-size="$2,$3" --screenshot="$profile/$1.png" "file://$PWD/artwork.html#$1" > /dev/null 2>&1
    cwebp -quiet -q 88 -alpha_q 95 "$profile/$1.png" -o "$profile/$1.webp"
}
case "${1:-}" in
    device | window)
        sips -s format png "$source" --out shot.png > /dev/null
        [ "$1" = device ] && shoot device 904 432 || shoot window 920 690
        cp "$profile/$1.webp" "../images/screen-$3.webp"; ls -la "../images/screen-$3.webp" | awk '{print $5, $9}'; exit ;;
esac
all=(hero:900:420 button:330:66 controller:900:440 pipeline:900:452 hero-phone:440:486:3 controller-phone:440:664:3 pipeline-phone:440:742:3)
for item in "${all[@]}"; do IFS=: read -r n w h scale <<< "$item"; shoot "$n" "$w" "$h" "${scale:-2}" & done; wait
for item in "${all[@]}"; do cp "$profile/${item%%:*}.webp" ../images/; done
[ -z "${KEEP:-}" ] || cp "$profile"/*.png "$KEEP/"
ls -la ../images | awk '{print $5, $9}'
