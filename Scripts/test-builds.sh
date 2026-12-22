#!/bin/bash
# SPDX-License-Identifier: MPL-2.0
# Build disposable bundles and test the helper with simulated inputs only.
set -euo pipefail
cd "$(dirname "$0")/.."
if (( EUID == 0 )); then
    echo "Run as a regular user." >&2
    exit 1
fi
out=$(mktemp -d "${TMPDIR:-/tmp}/pizza-builds.XXXXXXXX")
trap 'rm -rf "$out"' EXIT
export PIZZA_BUILD_DIR="$out/build"
unset PYTHONOPTIMIZE
xcodebuild -version
xcrun --sdk macosx --show-sdk-version
xcrun swift --version
python3 --version

PIZZA_APP_DIR="$out/native" Scripts/build-menu.sh --native
PIZZA_APP_DIR="$out/shortcuts" Scripts/build-menu.sh --shortcuts
Scripts/package-control.sh "$out/native"
python3 Scripts/check-identity.py "$out/native" "$out/shortcuts"
python3 Scripts/check-confirmation.py
Scripts/check-desk-lab.sh
Scripts/check-stage1.sh "$out/build/native"
python3 Scripts/check-return.py "$out/build/native"
python3 Scripts/check-control-update.py "$out/native"
python3 Scripts/check-live-update.py "$out/build/native" "$out/native"
