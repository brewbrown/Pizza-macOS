#!/bin/sh
# SPDX-License-Identifier: MPL-2.0
# Packaged postinstall. No input paths, labels or commands come from the app.
set -eu
export PATH=/usr/bin:/bin:/usr/sbin:/sbin
unset CDPATH ENV BASH_ENV PERL5LIB PERL5OPT
umask 077
test "$3" = /
test "$(id -u)" = 0
mode=@MODE@
here=$(cd "$(dirname "$0")" && pwd -P)
label=system/local.pizza.control
bin=/Library/PrivilegedHelperTools/local.pizza.control
plist=/Library/LaunchDaemons/local.pizza.control.plist
journal=/private/var/db/local.pizza.session/session.json
previous=/private/var/db/@PREVIOUS@
legacy=/Library/LaunchDaemons/local.pizza.auto50.plist
idle() {
    test ! -L "$previous" && test ! -L "${journal%/*}" &&
    test ! -e "$previous/session.json" && test ! -L "$previous/session.json" &&
    test ! -e "$journal" && test ! -L "$journal" && test ! -e "$legacy"
}
idle || { echo 'Restore the prior limit and remove the old automatic helper first. / 기존 한도 복원 및 이전 자동 도우미 제거 후 진행하세요.' >&2; exit 1; }
for item in "$bin" "$plist"; do
    test ! -L "$item"
    if test -e "$item"; then test -f "$item" && test "$(stat -f %u "$item")" = 0 || exit 1; fi
done
stage=$(mktemp -d /private/var/db/pizza-update.XXXXXXXX)
running=no
changed=no
committed=no
finish() {
    status=$?
    trap - EXIT HUP INT TERM
    set +e
    if test "$committed" != yes; then
        echo "PizzaControl failed: mode=$mode, status=$status, previous=$running, changed=$changed" >&2
        if test "$changed" = yes; then
            if launchctl print "$label" >/dev/null 2>&1; then
                launchctl bootout "$label" || exit 1
            fi
            if test -f "$stage/oldbin"; then mv -f "$stage/oldbin" "$bin" || exit 1; else rm -f "$bin"; fi
            if test -f "$stage/oldplist"; then mv -f "$stage/oldplist" "$plist" || exit 1; else rm -f "$plist"; fi
        fi
        if test "$running" = yes && ! launchctl print "$label" >/dev/null 2>&1; then
            launchctl bootstrap system "$plist" || exit 1
        fi
    fi
    rm -rf "$stage"
    exit "$status"
}
trap finish EXIT
trap 'exit 1' HUP INT TERM
if test "$mode" = install; then
    install -o root -g wheel -m 755 "$here/helper" "$stage/newbin"
    install -o root -g wheel -m 644 "$here/service.plist" "$stage/newplist"
    test "$(shasum -a 256 "$stage/newbin" | cut -c1-64)" = '@HELPER@'
    test "$(shasum -a 256 "$stage/newplist" | cut -c1-64)" = '@PLIST@'
    codesign --verify --strict "$stage/newbin"
    plutil -lint "$stage/newplist"
    for folder in /Library/PrivilegedHelperTools /Library/LaunchDaemons; do
        test ! -L "$folder"
        if test ! -d "$folder"; then install -d -o root -g wheel -m 755 "$folder"; fi
        test "$(stat -f %u "$folder")" = 0
    done
fi
if test -f "$bin"; then cp -p "$bin" "$stage/oldbin"; fi
if test -f "$plist"; then cp -p "$plist" "$stage/oldplist"; fi
if launchctl print "$label" >/dev/null 2>&1; then
    if test -f "$stage/oldbin" && test -f "$stage/oldplist"; then
        running=yes
    elif test "$mode" = install && test ! -e "$bin" && test ! -e "$plist"; then
        # The legacy payload can be gone while launchd still has a stale job.
        # Only repair this exact job, after validating the replacement above.
        launchctl print "$label" | sed -n 's/^[[:space:]]*program = //p' | grep -Fxq "$bin" || exit 1
        echo "PizzaControl: repairing registration without installed files" >&2
        running=orphan
    else
        echo "PizzaControl: incomplete backup; existing registration preserved" >&2
        exit 1
    fi
    idle || exit 1
    launchctl bootout "$label"
    n=0
    while launchctl print "$label" >/dev/null 2>&1; do
        n=$((n+1))
        test "$n" -le 15 || exit 1
        sleep 1
    done
fi
# A request could have arrived during package verification or shutdown.
idle || exit 1
changed=yes
if test "$mode" = install; then
    mv -f "$stage/newbin" "$bin"
    mv -f "$stage/newplist" "$plist"
    launchctl bootstrap system "$plist"
    launchctl print "$label" >/dev/null
else
    test "$mode" = remove
    rm -f "$plist" "$bin"
fi
committed=yes
# A full, idle installation supersedes previous client approvals.
rm -f /private/var/db/local.pizza.session/client.pending /private/var/db/local.pizza.session/client.active
