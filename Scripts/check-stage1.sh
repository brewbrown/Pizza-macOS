#!/bin/sh
# SPDX-License-Identifier: MPL-2.0
# Pass the native intermediate directory produced by build-menu.sh.
# Uses subprocess exit events and an in-memory battery only.
set -eu
cd "$(dirname "$0")/.."
p=${1:-.build/0.9.38/menu/native}
test "$(id -u)" != 0
d=$(mktemp -d /tmp/pizza-state-test.XXXXXXXX)
trap 'rm -rf "$d"' EXIT
xcrun clang -Wall -Werror Scripts/check-owner-events.c -o "$d/events"
"$d/events"
# Use the same isolated UpdateTransfer and mock session as the live update checks.
python3 Scripts/check-live-update.py "$p" --stage1
