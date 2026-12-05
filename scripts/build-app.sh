#!/bin/bash
# Builds a release MonitorSound.app into build/.
#   scripts/build-app.sh            build only
#   scripts/build-app.sh --install  build and copy to /Applications
# Signs with $SIGN_IDENTITY (e.g. "Developer ID Application: ...") if set, otherwise ad-hoc.
set -euo pipefail
cd "$(dirname "$0")/.."

swift build -c release --arch arm64
BIN="$(swift build -c release --arch arm64 --show-bin-path)"
APP=build/MonitorSound.app
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS"
cp "$BIN/MonitorSound" "$APP/Contents/MacOS/"
cp Support/Info.plist "$APP/Contents/"

if [[ -n "${SIGN_IDENTITY:-}" ]]; then
    codesign --force --options runtime --timestamp --sign "$SIGN_IDENTITY" "$APP"
else
    codesign --force --sign - "$APP"
fi
echo "Built $APP"

if [[ "${1:-}" == "--install" ]]; then
    pkill -x MonitorSound 2>/dev/null || true
    rm -rf /Applications/MonitorSound.app
    cp -R "$APP" /Applications/
    echo "Installed /Applications/MonitorSound.app"
fi
