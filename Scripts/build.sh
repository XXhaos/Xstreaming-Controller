#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
mode="${1:-release}"
[[ $mode == qa || $mode == release ]] || { echo "Usage: $0 [qa|release]" >&2; exit 2; }
name="XStreaming Controller"
mkdir -p build dist
npm run typecheck
npm run build:web
swift Scripts/icon.swift build/Controller.iconset
iconutil -c icns build/Controller.iconset -o build/Controller.icns
app="dist/$name.app"
flags=(-O -whole-module-optimization)
sources=(Sources/*.swift)
arches=(arm64 x86_64)
if [[ $mode == qa ]]; then
  app="build/$name QA.app"
  arches=("$(uname -m)")
  flags=(-D QA -Onone)
  sources+=(Tests/SurfaceQA.swift)
fi
stage="$(mktemp -d "$PWD/build/App.XXXXXX")"
trap 'rm -rf "$stage"' EXIT
bundle="$stage/$name.app/Contents"
mkdir -p "$bundle/MacOS" "$bundle/Resources"
cp Resources/Info.plist "$bundle/"
if [[ $mode == qa ]]; then
  /usr/libexec/PlistBuddy -c "Set :CFBundleIdentifier local.xstreaming.controller.qa" "$bundle/Info.plist"
fi
cp -R Resources/{index.html,LICENSE-XStreaming.txt} build/web/{ui.js,ui.css,stream.js,signin-start.js,LICENSE-*.txt} build/Controller.icns "$bundle/Resources/"
bins=()
for arch in "${arches[@]}"; do
  binary="$stage/$arch"
  archFlags=("${flags[@]}")
  # The Apple Silicon-only 27.x CLT ships no x86_64 slice for the
  # optional variadic-generics back-deployment archive. This code uses
  # no parameter packs. Require the normal linker to resolve every symbol.
  archive="$(xcode-select -p)/usr/lib/swift/macosx/libswiftCompatibilityPacks.a"
  if [[ $arch == x86_64 && -f $archive ]] && ! xcrun lipo -archs "$archive" | grep -qw x86_64; then
    archFlags+=(-runtime-compatibility-version none)
  fi
  xcrun swiftc -swift-version 5 -target "$arch-apple-macos13.0" \
    "${archFlags[@]}" "${sources[@]}" -o "$binary"
  bins+=("$binary")
done
xcrun lipo -create "${bins[@]}" -output "$bundle/MacOS/$name"
chmod +x "$bundle/MacOS/$name"
plutil -lint "$bundle/Info.plist"
codesign --force --sign - --timestamp=none "$stage/$name.app"
codesign --verify --strict --deep "$stage/$name.app"
if [[ -e "$app" ]]; then mv "$app" "$stage/previous.app"; fi
mv "$stage/$name.app" "$app"
echo "$app"
