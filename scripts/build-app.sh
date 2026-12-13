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
cp live/MK3Live/*.py live/MK3Live/instruments.json "$resources/Remote Scripts/MK3Live/"
cp README.md "$resources/Controller Guide.md"
cp scripts/export-pigments-racks.py "$resources/export-pigments-racks.py"
# PigmentsKit's ADGWriter patches the template at run time (state, compiled ParameterSettings, chain name id), so it is copied as-is.
if [ -f .local/MK3PigmentsTemplate.adg ]; then
    cp .local/MK3PigmentsTemplate.adg "$resources/"
elif [ -f "dist/MK3 Studio Bench Project/MK3 Pigments.adg" ]; then
    cp "dist/MK3 Studio Bench Project/MK3 Pigments.adg" "$resources/MK3PigmentsTemplate.adg"
fi
cp mac/PigmentsKit/Resources/catalog.json "$resources/PigmentsCatalog.json"
cp "$bin/MK3LiveHost" "$app/Contents/MacOS/"
cp mac/Info.plist "$app/Contents/Info.plist"
cp -R "$bin/MaschineLive_PanelKit.bundle" "$resources/"
cp -R "$bin/MaschineLive_NativeSynthKit.bundle" "$resources/"
cp mac/AppIcon.icns "$resources/AppIcon.icns"
python3 -B scripts/sign-app.py "$app"
codesign --verify --strict "$app"
python3 -B - "$app" <<'PY'
from pathlib import Path
import sys
sys.path.insert(0, "scripts")
from install import replace_tree
replace_tree(Path(sys.argv[1]), Path("dist/MK3Live.app"))
PY
codesign --verify --strict dist/MK3Live.app
