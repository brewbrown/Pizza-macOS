#!/bin/sh
# SPDX-License-Identifier: MPL-2.0
# Stages one exact CDHash. No launchctl, preference changes or executable input.
set -eu
export PATH=/usr/bin:/bin:/usr/sbin:/sbin
unset CDPATH ENV BASH_ENV PERL5LIB PERL5OPT
umask 077
test "$3" = /
test "$(id -u)" = 0
dir=/private/var/db/local.pizza.session
plist=/Library/LaunchDaemons/local.pizza.control.plist
session=$dir/session.json
next=@NEXT@
build=@BUILD@
protocol=@PROTOCOL@
owned() {
    test ! -L "$1" && test "$(stat -f %u "$1")" = 0 && test "$(stat -f %Lp "$1")" = "$2"
}
value() { plutil -extract "$1" raw -o - "$2"; }
owned "$dir" 755
owned "$plist" 644
owned "$session" 644
test "$(value phase "$session")" = observing
test "$(value protection.revision "$session")" = "$protocol"
test "$(value EnvironmentVariables.PIZZA_PROTOCOL "$plist")" = "$protocol"
id=$(value id "$session")
base=$(value EnvironmentVariables.PIZZA_CLIENT_HASH "$plist")
current=$base
installed=$(value EnvironmentVariables.PIZZA_CLIENT_BUILD "$plist")
if test -e "$dir/client.active"; then
    owned "$dir/client.active" 644
    line=$(cat "$dir/client.active")
    read -r previous previousClient currentPin previousID previousBuild <<LINE
$line
LINE
    if test "$previous" = "$base"; then current=$currentPin; installed=$previousBuild; fi
fi
for pin in "$base" "$current" "$next"; do
    test "${#pin}" = 40
    case "$pin" in *[!a-f0-9]*) exit 1 ;; esac
done
test "$build" -gt "$installed"
test "$current" != "$next"
test "$base" != "$next"
temp=$(mktemp "$dir/approval.XXXXXXXX")
trap 'rm -f "$temp"' EXIT
printf '%s %s %s %s %s' "$base" "$current" "$next" "$id" "$build" > "$temp"
chmod 644 "$temp"
test "$(value id "$session")" = "$id"
test "$(value phase "$session")" = observing
mv -f "$temp" "$dir/client.pending"
