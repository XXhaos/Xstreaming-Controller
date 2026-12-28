#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
stage="$(mktemp -d "$PWD/build/BackgroundTest.XXXXXX")"
trap 'rm -rf "$stage"' EXIT
cp Resources/index.html build/web/{ui.js,ui.css,signin-start.js,stream.js} "$stage/"
xcrun swiftc -swift-version 5 -D ACCOUNT_INTEGRATION -parse-as-library \
  Sources/{AccountShortcut,AppDelegate,Capture,DeviceCode,FrameBuffer,GuideRecognition,GuideVision,InputSources,Preferences,StreamActions,StreamLink,Windows}.swift \
  Tests/{FlowTests,BackgroundFlow}.swift -o "$stage/background-check"
"$stage/background-check"
if [[ -n "${XSC_ELECTRON:-}" ]]; then
    "$XSC_ELECTRON" --user-data-dir="$stage/OfflineProfile" Tests/BackgroundWindow.cjs
fi
