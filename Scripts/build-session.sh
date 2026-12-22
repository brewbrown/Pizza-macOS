#!/bin/sh
# SPDX-License-Identifier: MPL-2.0
set -eu
cd "$(dirname "$0")/.."
out="$1"
app="$2"
target=arm64-apple-macosx26.4
bin="$app/Contents/Helpers/PizzaSession"
mkdir -p "$app/Contents/Helpers" "$app/Contents/Resources/Session"
xcrun clang -target "$target" -fobjc-arc -Wall -Wextra -Werror -O2 -c Native/SessionIO.m -o "$out/SessionIO.o"
xcrun swiftc -swift-version 6 -target "$target" -O -parse-as-library -module-cache-path "$out/modules" \
   -I Sources/PizzaSignals/include -I "$out" -L "$out" -lPizzaCore -framework Security "$out/Signals.o" "$out/SessionIO.o" \
   -import-objc-header Native/SessionIO.h Native/PizzaSession.swift Native/ChargeSupervisor.swift Native/UpdateTransfer.swift Native/Auto50.swift -o "$bin"
codesign --force --sign - --options runtime "$bin"
hash=$(/usr/bin/shasum -a 256 "$bin" | /usr/bin/cut -c1-64)
make_session_launcher() {
    file="$app/Contents/Resources/Session/$1.command"
    shift
    cat > "$file" <<'LAUNCH'
#!/bin/sh
set -eu
export PATH=/usr/bin:/bin:/usr/sbin:/sbin
unset CDPATH ENV BASH_ENV PERL5LIB PERL5OPT
cd "$(/usr/bin/dirname "$0")/../../Helpers"
helper="$PWD/PizzaSession"
if [ ! -f "$helper" ] || [ -L "$helper" ]; then echo "Could not verify the helper. / 보조 프로그램을 확인하지 못했습니다."; exit 1; fi
/usr/bin/codesign --verify --strict "$helper"
digest=$(/usr/bin/shasum -a 256 "$helper" | /usr/bin/cut -c1-64)
LAUNCH
    printf 'if [ "$digest" != "%s" ]; then echo "Build mismatch. / 빌드가 일치하지 않습니다."; exit 1; fi\n' "$hash" >> "$file"
    case "$1" in
        --remove-auto) echo 'echo "Removing the 50% reapply helper. The limit will stay unchanged. / 50% 자동 재적용 도우미를 제거합니다. 한도는 바꾸지 않습니다."' >> "$file" ;;
        *) echo 'echo "Pizza · Admin authentication is required only for this run. / Pizza · 관리자 인증은 이번 실행에만 필요합니다."' >> "$file" ;;
    esac
    # The initial unprivileged shell opens the binary before authentication.
    # Root uses only a fixed, bounded stdin stream, never a user-controlled path.
    cat >> "$file" <<'STAGE'
exec /usr/bin/sudo -k -H -- /usr/bin/env -i PATH=/usr/bin:/bin:/usr/sbin:/sbin HOME=/var/root LANG=en_US.UTF-8 /bin/sh -c '
set -eu
umask 077
cd /private/var/tmp
vault=$(/usr/bin/mktemp -d /private/var/tmp/local.pizza.XXXXXXXX)
copy="$vault/PizzaSession"
cleanup() { /bin/rm -f "$copy"; /bin/rmdir "$vault"; }
trap cleanup EXIT
/usr/bin/head -c 8388608 > "$copy"
/bin/chmod 0500 "$copy"
[ "$(/usr/bin/shasum -a 256 "$copy" | /usr/bin/cut -c1-64)" = "$1" ] || exit 94
/usr/bin/codesign --verify --strict "$copy"
shift
"$copy" "$@" </dev/tty
STAGE
    printf "' pizza %s %s < \"\$helper\"\n" "$hash" "$*" >> "$file"
    chmod 755 "$file"
    /bin/sh -n "$file"
}
make_session_launcher remove-auto --remove-auto
make_session_launcher check --check
make_session_launcher verify-75 --verify-75
make_session_launcher recover --recover
for i in 50 55 60 65 70 75; do
    make_session_launcher "trial-$i" --trial "$i"
    make_session_launcher "lower-$i" --lower "$i"
done
