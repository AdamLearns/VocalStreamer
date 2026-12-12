#!/bin/sh
set -eu
cd "$(dirname "$0")"

swift build -c release --product VocalStreamer
bin="$(swift build -c release --show-bin-path)"
app=".build/VocalStreamer.app"
mkdir -p "$app/Contents/MacOS"
cp Info.plist "$app/Contents/Info.plist"
install -m 755 "$bin/VocalStreamer" "$app/Contents/MacOS/VocalStreamer"
codesign --force --sign "${CODE_SIGN_IDENTITY:--}" "$app"
codesign --verify --strict "$app"
printf 'Built %s/%s\n' "$PWD" "$app"
