#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
app="${1:-dist/XStreaming Controller.app}"
bin="$app/Contents/MacOS/XStreaming Controller"
res="$app/Contents/Resources"
test -f "$bin" && test -f "$res/stream.js" && test ! -e "$res/home.js"
test "$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' "$app/Contents/Info.plist")" = local.xstreaming.controller
codesign --verify --deep --strict --all-architectures "$app"
case "$(xcrun lipo -archs "$bin")" in
    "arm64 x86_64"|"x86_64 arm64") ;;
    *) echo "Expected a universal arm64 and x86_64 application" >&2; exit 1 ;;
esac
work="$(mktemp -d "${TMPDIR:-/tmp}/XSC-Audit.XXXXXX")"
trap 'rm -rf "$work"' EXIT
for arch in arm64 x86_64; do
    xcrun nm -arch "$arch" -u "$bin" > "$work/$arch.symbols"
    xcrun strings -arch "$arch" "$bin" > "$work/$arch.strings"
    if grep -Eq 'CGEvent(Post|Create|Tap|Source)|AXUIElement|AXIsProcessTrusted|RegisterEventHotKey|addGlobalMonitorForEvents|NSEventMaskKey|NSAppleScript|osascript|IOHIDUserDevice|_listen$|_bind$|_socket$|_connect$|--remote-debugging-port|XSC_QA_|XSC_TEST_|XSC_TRACE_DRAG|diagnose\(|SurfaceQA|request\.txt|/Users/[^/]+/' "$work/$arch."*; then
        echo "Release contains a prohibited input, network, QA or private path reference" >&2
        exit 1
    fi
    for required in TISCopyCurrentKeyboardInputSource TISSelectInputSource TISCreateInputSourceList NSPasteboard; do
        grep -q "$required" "$work/$arch.symbols"
    done
    grep -q -- '--remote-debugging-pipe' "$work/$arch.strings"
    echo "$arch verified. No system key posting, global monitor, Accessibility, listening socket or QA symbols."
done
if grep -Eq 'diagnose|getVideoPlaybackQuality|XSC_QA_|Input\.dispatch|dispatchEvent\(|new KeyboardEvent|WebSocket\(|fetch\(|XMLHttpRequest|localStorage|sessionStorage|\.cookie|nodeIntegration' "$res/stream.js"; then
  echo "Unsupported bridge operation found in release." >&2
  exit 1
fi
for required in '_mouseKeyboardConfig' 'onKeyDown' 'onKeyUp' 'queueGamepadState' 'mergeState'; do
  grep -q "$required" "$res/stream.js"
done
for required in 'image/png' 'drawImage' 'onDisconnect'; do
  grep -q "$required" "$res/stream.js"
done
if grep -Eq 'startConsole|requestConsole|HomeScope|--auto-connect|location[.]assign[(]|Start XStreaming stream|Open app only|打开 XStreaming 串流|仅打开应用' "$res/stream.js" "$res/ui.js" "$work/"*.strings; then
  echo "Unexpected automatic stream start in manual-launch release" >&2; exit 1
fi
grep -q 'Open XStreaming' "$res/ui.js"
if grep -Eq 'powerOff|onDisconnectPowerOff|getDisplayMedia|Page.captureScreenshot|CGWindowListCreateImage|screencapture' "$res/stream.js" "$work/"*.strings; then
  echo "Unexpected power-off or desktop capture path" >&2; exit 1
fi
grep -q "connect-src 'none'" "$res/index.html"
if find "$app" \( -name '*.map' -o -name 'app.asar' -o -name '*QA*' -o -name 'node_modules' \) | grep -q .; then
  echo "Unexpected release payload" >&2
  exit 1
fi
echo "Release bundle verified."
