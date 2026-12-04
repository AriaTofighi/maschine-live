#!/bin/sh
set -eu
cd "$(dirname "$0")/.."
swift build -c release --product MK3LiveHost
bin=$(swift build -c release --show-bin-path)
mkdir -p dist
stage=$(mktemp -d dist/.mk3live-build.XXXXXX)
trap 'rm -rf "$stage"' EXIT
app="$stage/MK3Live.app"
resources="$app/Contents/Resources"
mkdir -p "$app/Contents/MacOS" "$resources/Remote Scripts/MK3Live"
cp vendor/MK3Kit/LICENSE "$resources/MK3Kit-LICENSE.txt"
cp live/MK3Live/*.py "$resources/Remote Scripts/MK3Live/"
cp README.md "$resources/Controller Guide.md"
cp "$bin/MK3LiveHost" "$app/Contents/MacOS/"
cp mac/Info.plist "$app/Contents/Info.plist"
cp mac/AppIcon.icns "$resources/AppIcon.icns"
codesign --force --sign "${MK3_SIGN_IDENTITY:--}" --identifier local.maschinelive.host "$app"
codesign --verify --strict "$app"
python3 -B - "$app" <<'PY'
from pathlib import Path
import sys
sys.path.insert(0, "scripts")
from install import replace_tree
replace_tree(Path(sys.argv[1]), Path("dist/MK3Live.app"))
PY
codesign --verify --strict dist/MK3Live.app
