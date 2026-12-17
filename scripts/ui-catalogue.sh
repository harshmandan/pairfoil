#!/bin/zsh
# Renders every screen and state to PNGs for design review. Windows come
# to the front while it runs, so each is captured as the active window
# with real focus (behind other windows, some controls drew unfocused).
# Pass --behind to keep them behind other windows instead. Pass a folder
# to write to; defaults to ./build/ui-catalogue.
#   scripts/ui-catalogue.sh [--behind] [folder]
set -euo pipefail
cd "$(dirname "$0")/.."
front=1
if [[ "${1:-}" == "--behind" ]]; then front=""; shift; fi
out="${1:-$PWD/build/ui-catalogue}"
derived="$(mktemp -d)"
trap 'rm -rf "$derived"' EXIT
rm -rf "$out" && mkdir -p "$out"
env DEVELOPER_DIR=${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer} \
  TEST_RUNNER_PAIRFOIL_SNAPSHOT_DIR="$out" \
  ${front:+TEST_RUNNER_PAIRFOIL_SNAPSHOT_FRONT=1} \
  xcodebuild test -project Pairfoil.xcodeproj -scheme Pairfoil -destination 'platform=macOS' \
  -only-testing:PairfoilTests/UISnapshots/renderCatalogue\(\) \
  -only-testing:PairfoilTests/UISnapshots/renderCatalogueScreens\(\) \
  -derivedDataPath "$derived" -quiet
ls "$out" | wc -l | xargs echo "images:"
echo "$out"
