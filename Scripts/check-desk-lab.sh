#!/bin/sh
# SPDX-License-Identifier: MPL-2.0
set -eu
cd "$(dirname "$0")/.."
# This is a simulator. The system adapter is not linked.
[ "$#" -le 1 ] || exit 2
out="$(mktemp -d /tmp/pizza-desk.XXXXXXXX)"
trap 'rm -rf "$out"' EXIT
core="${PIZZA_BUILD_DIR:-$PWD/.build/0.9.38/menu}/native"
[ -f "$core/PizzaCore.swiftmodule" ] && [ -f "$core/Signals.o" ] || { echo "Build the native application first."; exit 1; }
core="$(cd "$core" && pwd -P)"
target=arm64-apple-macosx26.4
xcrun clang -target "$target" -fobjc-arc -Wall -Wextra -Werror -DPIZZA_DEVELOPMENT_BACKEND=1 -fsyntax-only Lab/Desk60IO.m
xcrun swiftc -swift-version 6 -target "$target" -module-cache-path "$core/modules" \
    -I Sources/PizzaSignals/include -I "$core" -import-objc-header Lab/Desk60IO.h \
    -parse-as-library -DPIZZA_DEVELOPMENT_BACKEND -typecheck Lab/*.swift
xcrun swiftc -swift-version 6 -target "$target" -module-cache-path "$core/modules" \
    -I Sources/PizzaSignals/include -I "$core" -L "$core" -lPizzaCore \
    -import-objc-header Lab/Desk60IO.h -parse-as-library Lab/*.swift "$core/Signals.o" -Xlinker -dead_strip -o "$out/Desk60Lab"
if nm "$out/Desk60Lab" | grep -E 'labCommitLimit|CFPreferencesSetValue|_notify_post'; then exit 5; fi
"$out/Desk60Lab" --self-test
if [ "$#" -eq 1 ]; then "$out/Desk60Lab" --replay "$1"; fi
