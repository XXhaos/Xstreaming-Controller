#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
bash Scripts/build.sh qa
app="build/XStreaming Controller QA.app"
# Remove only the disposable test bundle, including on assertion failures.
cleanup() {
    if [[ -e "$app" && "$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' "$app/Contents/Info.plist")" = local.xstreaming.controller.qa ]]; then
        /System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister -u "$app" >/dev/null 2>&1 || true
        rm -rf "$app"
    fi
}
trap cleanup EXIT
# Runs entirely against our own panel. No XStreaming instance is started.
rm -f build/panel-frames.json
"$app/Contents/MacOS/XStreaming Controller"
# Feed the exact, serialized click and drag samples through the standalone
# release bridge and xstreaming-player's own driver and packet encoder.
node Tests/replay.cjs "$app/Contents/Resources/stream.js" build/panel-frames.json
