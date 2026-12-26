#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
bash Scripts/build.sh qa
app="build/XStreaming Controller QA.app"
# Runs entirely against our own panel. No XStreaming instance is started.
rm -f build/panel-frames.json
"$app/Contents/MacOS/XStreaming Controller"
# Feed the exact, serialized click and drag samples through the standalone
# release bridge and xstreaming-player's own driver and packet encoder.
node Tests/replay.cjs "$app/Contents/Resources/stream.js" build/panel-frames.json
