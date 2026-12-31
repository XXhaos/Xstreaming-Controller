#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
stage="$(mktemp -d "$PWD/build/BackgroundTest.XXXXXX")"
trap 'rm -rf "$stage"' EXIT
cp Resources/index.html build/web/{ui.js,ui.css,signin-start.js,stream.js} "$stage/"
xcrun swiftc -swift-version 5 -D ACCOUNT_INTEGRATION -parse-as-library \
  Sources/{AccountShortcut,AppDelegate,Capture,DeviceCode,FrameBuffer,GuideRecognition,GuideVision,GameQuit,QuitVision,ApexVision,ApexNavigator,ProfileVision,ProfileNavigator,TaskProgress,ConsoleProfiles,InputSources,Preferences,StreamActions,StreamLink,Windows}.swift \
  Tests/{FlowTests,BackgroundFlow}.swift -o "$stage/background-check"
"$stage/background-check"
if [[ -n "${XSC_ELECTRON:-}" ]]; then
    node Scripts/build-fixture.cjs
    assets="${XSC_TEST_ASSETS:-build/web}"
    for resource in build/offline-page.js "$assets/stream.js" "$assets/signin-start.js"; do
        [[ -s "$resource" && -r "$resource" ]] || { echo "Missing offline test resource: $resource" >&2; exit 1; }
    done
    "$XSC_ELECTRON" --user-data-dir="$stage/OfflineProfile" Tests/BackgroundWindow.cjs | tee "$stage/electron.log"
    # Some Electron exits return status zero even when the test did not finish.
    grep -Fxq 'PASS Electron without focus or foreground overlay' "$stage/electron.log" || {
        echo 'Electron stopped before completing the background checks.' >&2
        exit 1
    }
fi
