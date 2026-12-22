#!/bin/bash
# SPDX-License-Identifier: MPL-2.0
set -euo pipefail
cd "$(dirname "$0")/.."

scratch=$(mktemp -d "${TMPDIR:-/tmp}/pizza-localization.XXXXXXXX")
trap 'rm -rf "$scratch"' EXIT
swift build --build-tests --scratch-path "$scratch"
swift build --product pizza-probe --scratch-path "$scratch"
bin=$(swift build --show-bin-path --scratch-path "$scratch")

python3 Scripts/check-probe.py "$bin/pizza-probe"

# SwiftPM can produce a single package bundle or one bundle per test target.
shopt -s nullglob
bundles=("$bin"/*.xctest)
if (( ${#bundles[@]} == 0 )); then
    echo "SwiftPM produced no XCTest bundles." >&2
    exit 1
fi

for language in en ko; do
    for bundle in "${bundles[@]}"; do
        echo "Testing $language · ${bundle##*/}"
        PIZZA_EXPECTED_LANGUAGE="$language" xcrun xctest \
            -AppleLanguages "($language)" -pizzaLanguage system -XCTest All "$bundle"
    done
done
