#!/bin/sh
# SPDX-License-Identifier: MPL-2.0
set -eu
dir="${1:?release folder}"
app="$dir/Pizza.app"
codesign --verify --deep --strict "$app"
test "$(plutil -extract CFBundleIdentifier raw -o - "$app/Contents/Info.plist")" = local.pizza.battery.native
test "$(plutil -extract CFBundleExecutable raw -o - "$app/Contents/Info.plist")" = PizzaMenu
previous=$(cat Scripts/Migration/previous-session.txt)
case "$previous" in ""|*[!a-z.]*) exit 1 ;; esac
test "$previous" != local.pizza.session
pin=$(codesign -dv --verbose=4 "$app" 2>&1 | sed -n 's/^CDHash=//p')
test "${#pin}" = 40
build=$(plutil -extract CFBundleVersion raw -o - "$app/Contents/Info.plist")
protocol=$(plutil -extract PizzaControlProtocol raw -o - "$app/Contents/Info.plist")
case "$build$protocol" in *[!0-9]*) exit 1 ;; esac
stage=$(mktemp -d /tmp/pizzactl.XXXXXXXX)
trap 'rm -rf "$stage"' EXIT
mkdir -p "$stage/files/PrivilegedHelperTools" "$stage/files/LaunchDaemons" "$stage/load" "$stage/unload"
bin=/Library/PrivilegedHelperTools/local.pizza.control
cp "$app/Contents/Helpers/PizzaSession" "$stage/files/PrivilegedHelperTools/local.pizza.control"
plist="$stage/files/LaunchDaemons/local.pizza.control.plist"
cp Native/local.pizza.control.plist "$plist"
plutil -remove BundleProgram "$plist"
plutil -insert Program -string "$bin" "$plist"
# Replace the entire array. Setting index 0 can insert before the original argv[0].
plutil -replace ProgramArguments -json "[\"$bin\",\"--control\"]" "$plist"
test "$(plutil -extract ProgramArguments json -o - "$plist")" = "$(printf '["%s","--control"]' "$bin" | plutil -convert json -o - -)"
plutil -insert EnvironmentVariables.PIZZA_CLIENT_HASH -string "$pin" "$plist"
plutil -insert EnvironmentVariables.PIZZA_PROTOCOL -string "$protocol" "$plist"
plutil -insert EnvironmentVariables.PIZZA_CLIENT_BUILD -string "$build" "$plist"
chmod 644 "$plist"
chmod 755 "$stage/files/PrivilegedHelperTools/local.pizza.control"
mv "$stage/files/PrivilegedHelperTools/local.pizza.control" "$stage/load/helper"
mv "$plist" "$stage/load/service.plist"
helperHash=$(shasum -a 256 "$stage/load/helper" | cut -c1-64)
plistHash=$(shasum -a 256 "$stage/load/service.plist" | cut -c1-64)
for mode in install remove; do
    dest="$stage/load"
    if test "$mode" = remove; then dest="$stage/unload"; fi
    sed -e "s/@PREVIOUS@/$previous/" -e "s/@MODE@/$mode/" -e "s/@HELPER@/$helperHash/" -e "s/@PLIST@/$plistHash/" Scripts/control-transaction.sh > "$dest/postinstall"
    chmod 755 "$dest/postinstall"
    sh -n "$dest/postinstall"
done
# Keep the script-only receipt separate. Reusing the old payload identifier
# makes PackageKit obsolete both installed files before postinstall can back them up.
pkgbuild --nopayload --scripts "$stage/load" --identifier local.pizza.control.transaction --version "$build.0" "$dir/PizzaControl.pkg"
pkgbuild --nopayload --scripts "$stage/unload" --identifier local.pizza.control.remove --version "$build.0" "$dir/RemovePizzaControl.pkg"

mkdir "$stage/approve"
sed -e "s/@NEXT@/$pin/" -e "s/@BUILD@/$build/" -e "s/@PROTOCOL@/$protocol/" Scripts/approve-update.sh > "$stage/approve/postinstall"
chmod 755 "$stage/approve/postinstall"
sh -n "$stage/approve/postinstall"
pkgbuild --nopayload --scripts "$stage/approve" --identifier local.pizza.control.approve --version "$build.0" "$dir/PizzaUpdate.pkg"
