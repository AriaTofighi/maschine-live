#!/bin/sh
set -eu
cd "$(dirname "$0")/.."
swift build -c release --product MK3LiveHost
bin=$(swift build -c release --show-bin-path)
app=dist/MK3Live.app
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
cp vendor/MK3Kit/LICENSE "$app/Contents/Resources/MK3Kit-LICENSE.txt"
cp "$bin/MK3LiveHost" "$app/Contents/MacOS/"
cp mac/Info.plist "$app/Contents/Info.plist"
codesign --force --sign "${MK3_SIGN_IDENTITY:--}" --identifier local.maschinelive.host "$app"
codesign --verify --strict "$app"
