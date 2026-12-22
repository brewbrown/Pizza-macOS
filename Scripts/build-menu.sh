#!/bin/sh
# SPDX-License-Identifier: MPL-2.0
set -eu
cd "$(dirname "$0")/.."
mode="${1:---native}"
case "$mode" in
  --native)
    [ "$(uname -m)" = arm64 ] || { echo "Apple Silicon required" >&2; exit 1; }
    flavor=native
    flags="-DPIZZA_NATIVE"
    ;;
  --shortcuts)
    flavor=shortcuts
    flags=""
    ;;
  *) echo "usage: Scripts/build-menu.sh [--native|--shortcuts]" >&2; exit 2 ;;
esac
out="${PIZZA_BUILD_DIR:-$PWD/.build/0.9.38/menu}/$flavor"
mkdir -p "$out/modules"
# Use the same physical module cache path as the Python checks.
out="$(cd "$out" && pwd -P)"
target="$(uname -m)-apple-macosx13.0"
if [ "$flavor" = native ]; then target=arm64-apple-macosx26.4; fi
xcrun clang -target "$target" -O2 -Wall -Werror -I Sources/PizzaSignals/include -c Sources/PizzaSignals/Signals.c -o "$out/Signals.o"
xcrun swiftc -swift-version 6 -O $flags -I Sources/PizzaSignals/include -target "$target" -module-cache-path "$out/modules" \
  -parse-as-library -module-name PizzaCore -emit-module -emit-module-path "$out/PizzaCore.swiftmodule" \
  -emit-library -static Sources/PizzaCore/*.swift Sources/PizzaCore/Migration/*.swift -o "$out/libPizzaCore.a"
xcrun swiftc -swift-version 6 -O $flags -I Sources/PizzaSignals/include -target "$target" -module-cache-path "$out/modules" \
  -parse-as-library -I "$out" -L "$out" -lPizzaCore "$out/Signals.o" Sources/PizzaMenu/*.swift -o "$out/PizzaMenu"
staging="$(mktemp -d "${TMPDIR:-/tmp}/pizza-preview.XXXXXXXX")"
trap 'rm -rf "$staging"' EXIT
app="$staging/Pizza.app"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
cp LICENSE BRAND.md "$app/Contents/Resources/"
xcrun swiftc -O -target "$target" -module-cache-path "$out/modules" Scripts/make-pizza-icons.swift -o "$out/make-pizza-icons"
"$out/make-pizza-icons" "$staging" "$app/Contents/Resources"
cp "$out/PizzaMenu" "$app/Contents/MacOS/PizzaMenu"
cat > "$app/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>CFBundleDevelopmentRegion</key><string>en</string>
<key>CFBundleLocalizations</key><array><string>en</string><string>ko</string></array>
<key>CFBundleName</key><string>Pizza</string>
<key>CFBundleDisplayName</key><string>Pizza</string>
<key>CFBundleIdentifier</key><string>local.pizza.battery.preview</string>
<key>CFBundleExecutable</key><string>PizzaMenu</string>
<key>CFBundleIconFile</key><string>Pizza.icns</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>CFBundleShortVersionString</key><string>0.9.38</string>
<key>CFBundleVersion</key><string>50</string>
<key>PizzaControlProtocol</key><integer>48</integer>
<key>LSMinimumSystemVersion</key><string>13.0</string>
<key>LSUIElement</key><true/>
</dict></plist>
PLIST
if [ "$flavor" = native ]; then
  plutil -replace CFBundleIdentifier -string local.pizza.battery.native "$app/Contents/Info.plist"
  plutil -replace LSMinimumSystemVersion -string 26.4 "$app/Contents/Info.plist"
  mkdir -p "$app/Contents/Helpers"
  tool="$app/Contents/Helpers/PizzaPower"
  xcrun clang -target arm64-apple-macosx26.4 -Wall -Werror -fobjc-arc -O2 -framework Foundation -framework IOKit -I Sources/PizzaSignals/include Native/PizzaPower.m "$out/Signals.o" -o "$tool"
  codesign --force --sign - "$tool"
  xcrun clang -target "$target" -Wall -Werror -fobjc-arc -O2 -DPIZZA_RETURN -I Sources/PizzaSignals/include -c Native/PizzaPower.m -o "$out/TopUp.o"
  xcrun swiftc -swift-version 6 -target "$target" -O -parse-as-library -module-cache-path "$out/modules" \
    -I Sources/PizzaSignals/include -I "$out" -L "$out" -lPizzaCore -framework IOKit -framework Foundation \
    "$out/Signals.o" "$out/TopUp.o" -import-objc-header Native/TopUpBridge.h Native/PizzaReturn.swift -o "$app/Contents/Helpers/PizzaReturn"
  codesign --force --options runtime --sign - "$app/Contents/Helpers/PizzaReturn"
  Scripts/build-session.sh "$out" "$app"
fi
plutil -lint "$app/Contents/Info.plist"
codesign --force --options runtime --sign - "$app"
codesign --verify --deep --strict "$app"
destination="${PIZZA_APP_DIR:-$PWD/.build/0.9.38/$flavor}"
mkdir -p "$destination"
dest="$destination/Pizza.app"
if [ -e "$dest" ] || [ -L "$dest" ]; then
  echo "Pizza.app already exists. Choose an empty PIZZA_APP_DIR." >&2
  exit 1
fi
ditto --norsrc --noextattr "$app" "$dest"
codesign --verify --deep "$dest"
echo "$dest"
