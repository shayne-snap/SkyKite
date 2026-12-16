#!/bin/sh
# Build standalone SkyKite.app in one command (pure Swift, zero Python).
#
#   scripts/install.sh            release build of SkyKite.app
#   scripts/install.sh --debug    faster debug build
#   scripts/install.sh --open     open SkyKite.app when done
set -eu
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"

OPEN=0
for arg in "$@"; do
  case "$arg" in
    --debug) SKYKITE_CONFIG=debug; export SKYKITE_CONFIG ;;
    --open) OPEN=1 ;;
    -h|--help) sed -n '2,6p' "$0"; exit 0 ;;
    *) echo "unknown option: $arg (see --help)"; exit 2 ;;
  esac
done

fail() { printf '\nerror: %s\n' "$1" >&2; exit 1; }
START=$(date +%s)

[ "$(uname -s)" = Darwin ] || fail "SkyKite runs on macOS only."
MACOS_MAJOR=$(sw_vers -productVersion | cut -d. -f1)
[ "$MACOS_MAJOR" -ge 14 ] || fail "SkyKite needs macOS 14 or newer (this Mac has $(sw_vers -productVersion))."
command -v swift >/dev/null 2>&1 || fail "Swift is missing. Install Command Line Tools: xcode-select --install"
SWIFT_VERSION=$(swift --version 2>/dev/null | sed -n 's/.*Swift version \([0-9]*\)\..*/\1/p' | head -1)
[ "${SWIFT_VERSION:-0}" -ge 6 ] || fail "Swift 6 or newer is needed (found: $(swift --version 2>&1 | head -1))."

"$ROOT/app/scripts/bundle.sh"

END=$(date +%s)
printf '\n==> Ready in %ds\n' "$((END - START))"
echo "    open app/build/SkyKite.app"
if [ "$OPEN" = 1 ]; then
  open "$ROOT/app/build/SkyKite.app"
fi
