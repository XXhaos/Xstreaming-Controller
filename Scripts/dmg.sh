#!/bin/bash
# Build a self-contained, read-only image. No Finder scripting or credentials.
set -euo pipefail
cd "$(dirname "$0")/.."
name="XStreaming Controller"
version=$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' Resources/Info.plist)
if [[ "${1:-}" != --reuse-build ]]; then bash Scripts/build.sh release; fi
app="$PWD/dist/$name.app"
bash Scripts/verify.sh "$app"
tmp="$(mktemp -d "$PWD/build/Installer.XXXXXX")"
mount="$tmp/mount"
mkdir "$mount"
mounted=false
cleanup() {
    if [[ $mounted == true ]]; then
        hdiutil detach "$mount" -quiet || { echo "Could not eject $mount, leaving the stage intact." >&2; return; }
    fi
    rm -rf "$tmp"
}
trap cleanup EXIT
folder="$tmp/$name"
mkdir "$folder"
ditto "$app" "$folder/$name.app"
ln -s /Applications "$folder/Applications"
cp Resources/QuickStart.txt "$folder/安装与使用.txt"
cp Resources/Installer.layout "$folder/.DS_Store"
cp "$app/Contents/Resources/Controller.icns" "$folder/.VolumeIcon.icns"
SetFile -a C "$folder"
if diskutil image create from --help >/dev/null 2>&1; then
    # A folder-based APFS conversion silently drops Finder's root .DS_Store
    # on some releases. Write it to a temporary local image before conversion.
    diskutil image create blank --size 96m --format RAW --volumeName "$name" "$tmp/Stage.dmg"
    diskutil image attach --nobrowse --mountPoint "$mount" "$tmp/Stage.dmg" >/dev/null
    mounted=true
    ditto "$folder" "$mount"
    SetFile -a C "$mount"
    hdiutil detach -quiet "$mount"
    mounted=false
    diskutil image create from --format UDZO "$tmp/Stage.dmg" "$tmp/Release.dmg"
else
    hdiutil create -srcfolder "$folder" -format UDZO -fs HFS+ -volname "$name" "$tmp/Release.dmg"
fi
codesign --force --sign - --timestamp=none "$tmp/Release.dmg"
hdiutil verify -quiet "$tmp/Release.dmg"
codesign --verify --strict "$tmp/Release.dmg"
mkdir -p "$mount"
if diskutil image attach --help >/dev/null 2>&1; then
    diskutil image attach --readOnly --nobrowse --mountPoint "$mount" "$tmp/Release.dmg" >/dev/null
else
    hdiutil attach -readonly -nobrowse -noautoopen -mountpoint "$mount" "$tmp/Release.dmg" >/dev/null
fi
mounted=true
test "$(readlink "$mount/Applications")" = "/Applications"
cmp "$mount/安装与使用.txt" Resources/QuickStart.txt
cmp "$mount/.DS_Store" Resources/Installer.layout
test ! -e "$mount/XStreaming.app"
bash Scripts/verify.sh "$mount/$name.app"
ditto "$mount/$name.app" "$tmp/Test Copy/$name.app"
hdiutil detach -quiet "$mount"
mounted=false
codesign --verify --strict --deep --all-architectures "$tmp/Test Copy/$name.app"
cmp "$tmp/Test Copy/$name.app/Contents/MacOS/$name" "$app/Contents/MacOS/$name"
out="$PWD/dist/XStreaming-Controller-$version-universal.dmg"
mv "$tmp/Release.dmg" "$out"
shasum -a 256 "$out"
