#!/usr/bin/env bash
# Builds Vaka.app. SwiftPM produces a bare executable, so the .app bundle is
# assembled here — LSUIElement has to live in a real bundle Info.plist for the
# Dock icon to stay away.
set -euo pipefail
cd "$(dirname "$0")"

APP_NAME="Vaka"
BUNDLE_ID="com.birkirlauf.vaka"
APP="dist/${APP_NAME}.app"
INSTALL=0
RUN=0

for arg in "$@"; do
    case "$arg" in
        --install) INSTALL=1 ;;
        --run)     RUN=1 ;;
        -h|--help)
            echo "usage: $0 [--install] [--run]"
            echo "  --install  copy the built app to /Applications"
            echo "  --run      relaunch the app after building"
            exit 0 ;;
        *) echo "unknown option: $arg" >&2; exit 2 ;;
    esac
done

echo "==> Building (release)"
swift build -c release --product "$APP_NAME"

BIN_DIR="$(swift build -c release --product "$APP_NAME" --show-bin-path)"
BIN="${BIN_DIR}/${APP_NAME}"
if [[ ! -x "$BIN" ]]; then
    echo "error: no executable at $BIN" >&2
    exit 1
fi

echo "==> Assembling ${APP}"
rm -rf "$APP"
mkdir -p "${APP}/Contents/MacOS" "${APP}/Contents/Resources"
cp "$BIN" "${APP}/Contents/MacOS/${APP_NAME}"
cp Resources/Info.plist "${APP}/Contents/Info.plist"
printf 'APPL????' > "${APP}/Contents/PkgInfo"

# Ad-hoc signing gives the bundle a new identity on every build, and macOS will
# not grant notification authorization to one. Any real identity — the free
# "Apple Development" cert from an Apple ID is enough — makes it stable.
SIGN_ID="${VAKA_SIGN_IDENTITY:-}"
if [[ -z "$SIGN_ID" ]]; then
    SIGN_ID="$(security find-identity -v -p codesigning 2>/dev/null \
        | awk -F'"' '/Developer ID Application:|Apple Development:/ {print $2; exit}')"
fi

if [[ -n "$SIGN_ID" ]]; then
    echo "==> Signing as: ${SIGN_ID}"
    codesign --force --sign "$SIGN_ID" --identifier "$BUNDLE_ID" "$APP"
else
    echo "==> Signing (ad-hoc — notifications will not be authorized)"
    codesign --force --sign - --identifier "$BUNDLE_ID" "$APP"
fi
codesign --verify --verbose=2 "$APP"

if [[ "$INSTALL" == 1 ]]; then
    echo "==> Installing to /Applications"
    # Quit the running copy first so the replace does not race a live process.
    osascript -e 'tell application "Vaka" to quit' >/dev/null 2>&1 || true
    pkill -x Vaka >/dev/null 2>&1 || true
    sleep 1
    rm -rf "/Applications/${APP_NAME}.app"
    cp -R "$APP" "/Applications/${APP_NAME}.app"
    APP="/Applications/${APP_NAME}.app"
fi

if [[ "$RUN" == 1 ]]; then
    echo "==> Launching"
    pkill -x Vaka >/dev/null 2>&1 || true
    sleep 1
    open "$APP"
fi

echo
echo "Built: ${APP}"
echo "Launch with: open \"${APP}\""
