#!/bin/sh
# Runs on both a workstation and OpenWrt; only changes an isolated /tmp tree.
set -eu
dir=$(CDPATH= cd "$(dirname "$0")" && pwd)
test_dir=$(mktemp -d /tmp/medved-guard-test.XXXXXX)
watch_pid=
cleanup() {
    [ -z "$watch_pid" ] || { kill "$watch_pid" 2>/dev/null || :; wait "$watch_pid" 2>/dev/null || :; }
    rm -rf "$test_dir"
}
trap cleanup EXIT
trap 'exit 1' INT TERM HUP
export MEDVED_ROOT=$test_dir/root MEDVED_INTERVAL=1 MEDVED_SETTLE=0
app=$MEDVED_ROOT/www/zm/app.js
backend=$MEDVED_ROOT/opt/zapret-manager-luci/backend.sh
html=$MEDVED_ROOT/www/zm-webui.html
reset_fixture() {
    rm -rf "$MEDVED_ROOT"
    mkdir -p "$(dirname "$app")" "$(dirname "$backend")" "$MEDVED_ROOT/tmp"
    cat > "$app" <<'JS'
var upstreamVersion = 'future-release';
var RADIO = [
    [ 'record', 'Record', 'rr_main96', 'hits' ],
    [ 'new_station', 'New upstream station', 'https://example.org/live', 'dance' ],
];
function radioUrl(i) { return RADIO[i][2]; }
JS
    cat > "$backend" <<'SH'
#!/bin/sh
UPSTREAM_FEATURE=retained
_ui_icy_url() {
    case "$1" in
        o_europa) echo "https://example.org/europa" ;;
        o_*) return 1 ;;
        *) echo "https://example.org/$1" ;;
    esac
}
SH
    printf '%s\n' '<html><body>' '<script src="/zm/app.js?v=future-release"></script>' '</body></html>' > "$html"
    chmod 755 "$backend"
}
signature() { sha256sum "$app" "$backend" "$html"; }
expect_rc() {
    expected=$1; shift
    rc=0
    sh "$dir/medved-radio.sh" "$@" > "$test_dir/out" 2>&1 || rc=$?
    if [ "$rc" -ne "$expected" ]; then cat "$test_dir/out"; echo "Expected $expected, got $rc" >&2; exit 1; fi
}

reset_fixture
sig=$(signature)
expect_rc 0 check
[ "$sig" = "$(signature)" ]
expect_rc 0 once
grep -q o_medved "$app"
grep -q o_medved "$backend"
grep -q 'v=future-release&amp;medved=' "$html"
grep -q new_station "$app"
grep -q UPSTREAM_FEATURE=retained "$backend"
[ -x "$backend" ]
sh -n "$backend"
result=$(sh -c '. "$1"; _ui_icy_url o_medved' sh "$backend")
[ "$result" = https://air.radiomedved.ru/rm320_main ]
sig=$(signature)
inodes=$(ls -i "$app" "$backend" "$html")
expect_rc 0 once
[ "$sig" = "$(signature)" ]
[ "$inodes" = "$(ls -i "$app" "$backend" "$html")" ]
echo 'PASS: restores station and metadata, preserves upstream changes, repeated run makes no writes'

reset_fixture
touch "$MEDVED_ROOT/tmp/zm_update_install.sh"
sig=$(signature)
expect_rc 3 once
[ "$sig" = "$(signature)" ]
echo 'PASS: waits while updater is active'

for broken in app backend html; do
    reset_fixture
    case "$broken" in
        app) sed 's/var RADIO =/const RADIO =/' "$app" > "$test_dir/broken"; cp "$test_dir/broken" "$app" ;;
        backend) sed 's/_ui_icy_url()/_renamed_icy_url()/' "$backend" > "$test_dir/broken"; cp "$test_dir/broken" "$backend" ;;
        html) printf '%s\n' '<script src="/zm/new-bundle.js"></script>' > "$html" ;;
    esac
    sig=$(signature)
    expect_rc 2 once
    [ "$sig" = "$(signature)" ]
done
echo 'PASS: incompatible frontend, backend or HTML leaves all files untouched'

reset_fixture
MEDVED_SETTLE=2 sh "$dir/medved-radio.sh" once > "$test_dir/race.log" 2>&1 &
watch_pid=$!
ready=0
for attempt in 1 2 3 4 5 6 7 8 9 10; do
    for staged in "$MEDVED_ROOT"/tmp/medved-radio-guard/work.*/html.new; do
        [ ! -s "$staged" ] || ready=1
    done
    [ "$ready" -eq 0 ] || break
    sleep 0.1
done
[ "$ready" -eq 1 ]
sig=$(signature)
touch "$MEDVED_ROOT/tmp/zm_update_install.sh"
rc=0; wait "$watch_pid" || rc=$?; watch_pid=
[ "$rc" -eq 3 ]
[ "$sig" = "$(signature)" ]
echo 'PASS: updater starting during staging prevents writes'

reset_fixture
sh "$dir/medved-radio.sh" watch > "$test_dir/watch.log" 2>&1 &
watch_pid=$!
await_station() {
    for attempt in 1 2 3 4 5 6 7 8 9 10; do
        if grep -q o_medved "$app" && grep -q o_medved "$backend" && grep -q medved= "$html"; then return 0; fi
        sleep 1
    done
    cat "$test_dir/watch.log"; return 1
}
await_station
touch "$MEDVED_ROOT/tmp/zm_update_install.sh"
sed '/o_medved/d' "$app" > "$test_dir/update-app"
sed '/o_medved/d' "$backend" > "$test_dir/update-backend"
mv "$test_dir/update-app" "$app"
mv "$test_dir/update-backend" "$backend"
printf '%s\n' '<script src="/zm/app.js?v=next-release"></script>' > "$html"
sleep 2
! grep -q o_medved "$app"
rm "$MEDVED_ROOT/tmp/zm_update_install.sh"
await_station
grep -q 'v=next-release&amp;medved=' "$html"
expect_rc 3 once
kill "$watch_pid"; wait "$watch_pid"; watch_pid=
echo 'PASS: watcher recovers replaced files after update ends; concurrent guard excluded'
