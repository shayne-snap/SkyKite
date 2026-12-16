#!/bin/sh
# Build SkyKite.app into app/build/.
#
#   scripts/bundle.sh                  release build, auto-selects a valid signing identity
#                                      (Developer ID or Apple Development) so macOS TCC
#                                      permissions survive rebuilds; falls back to ad-hoc
#   SKYKITE_CONFIG=debug scripts/bundle.sh
#                                      faster debug build
#   SKYKITE_SIGN_ID="-" scripts/bundle.sh
#                                      force ad-hoc signature
#   SKYKITE_SIGN_ID="Developer ID Application: Name (TEAMID)" scripts/bundle.sh
#                                      explicit signing identity (ready to notarize)
set -eu
cd "$(dirname "$0")/.."

CONFIG="${SKYKITE_CONFIG:-release}"
SIGN_ID="${SKYKITE_SIGN_ID:-}"
SIGN_LABEL=""
OUT="build"

if [ -z "$SIGN_ID" ]; then
  IDENTITIES="$(security find-identity -v -p codesigning 2>/dev/null || true)"
  LINE="$(printf '%s\n' "$IDENTITIES" | grep -m1 'Developer ID Application:' || true)"
  if [ -z "$LINE" ]; then
    LINE="$(printf '%s\n' "$IDENTITIES" | grep -m1 'Apple Development:' || true)"
  fi
  if [ -n "$LINE" ]; then
    SIGN_ID="$(printf '%s\n' "$LINE" | awk '{print $2}')"
    SIGN_LABEL="$(printf '%s\n' "$LINE" | sed -n 's/.*"\(.*\)".*/\1/p')"
  fi
fi

echo "==> swift build -c $CONFIG (SkyKiteApp)"
swift build -c "$CONFIG" --product SkyKiteApp
BIN="$(swift build -c "$CONFIG" --show-bin-path)"

mkdir -p "$OUT"
APP="$OUT/SkyKite.app"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN/SkyKiteApp" "$APP/Contents/MacOS/SkyKite"
cp Resources/SkyKite-Info.plist "$APP/Contents/Info.plist"
mkdir -p "$OUT/SkyKite.iconset"
swift scripts/icon.swift "$OUT/SkyKite.iconset"
iconutil -c icns "$OUT/SkyKite.iconset" -o "$APP/Contents/Resources/SkyKite.icns"
rm -rf "$OUT/SkyKite.iconset"
cp ../LICENSE "$APP/Contents/Resources/LICENSE"
printf 'APPL????' > "$APP/Contents/PkgInfo"

if [ -n "$SIGN_ID" ] && [ "$SIGN_ID" != "-" ]; then
  case "${SIGN_LABEL:-$SIGN_ID}" in
    *"Developer ID Application"*)
      codesign --force --options runtime --timestamp --entitlements Resources/SkyKite.entitlements --sign "$SIGN_ID" "$APP"
      ;;
    *)
      codesign --force --options runtime --entitlements Resources/SkyKite.entitlements --sign "$SIGN_ID" "$APP"
      ;;
  esac
else
  codesign --force --options runtime --entitlements Resources/SkyKite.entitlements --sign - "$APP"
fi
codesign --verify --strict "$APP"
plutil -lint "$APP/Contents/Info.plist" >/dev/null

echo "==> done: $APP ($(codesign -dv "$APP" 2>&1 | grep -E '^(Identifier|Authority|Signature)' | head -n 3 | tr '\n' ' '))"
if [ -z "$SIGN_ID" ] || [ "$SIGN_ID" = "-" ]; then
  echo "    ad-hoc signed; install an Apple Development or Developer ID cert so macOS permissions persist across rebuilds"
elif [ -n "$SIGN_LABEL" ]; then
  echo "    signed with $SIGN_LABEL ($SIGN_ID)"
fi
