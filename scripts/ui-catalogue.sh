#!/bin/zsh
# Renders every screen and state to PNGs for design review,
# behind other windows (no focus is taken). Pass a folder to write to;
# defaults to ./build/ui-catalogue.
#   scripts/ui-catalogue.sh [folder]
set -euo pipefail
cd "$(dirname "$0")/.."
out="${1:-$PWD/build/ui-catalogue}"
derived="$(mktemp -d)"
trap 'rm -rf "$derived"' EXIT
rm -rf "$out" && mkdir -p "$out"
DEVELOPER_DIR=${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer} \
TEST_RUNNER_PAIRFOIL_SNAPSHOT_DIR="$out" \
  xcodebuild test -project Pairfoil.xcodeproj -scheme Pairfoil -destination 'platform=macOS' \
  -only-testing:PairfoilTests/UISnapshots/renderCatalogue\(\) \
  -only-testing:PairfoilTests/UISnapshots/renderCatalogueScreens\(\) \
  -derivedDataPath "$derived" -quiet
ls "$out" | wc -l | xargs echo "images:"
echo "$out"
