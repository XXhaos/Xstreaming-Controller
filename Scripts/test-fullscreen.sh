#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
mkdir -p build
# This harness has no PrivatePipe, StreamLink, WebRTC, player or network.
xcrun swiftc -swift-version 5 -target "$(uname -m)-apple-macos13.0" \
  Sources/DeviceCode.swift Sources/Windows.swift Tests/FullScreen.swift -o build/offline-fullscreen
build/offline-fullscreen
