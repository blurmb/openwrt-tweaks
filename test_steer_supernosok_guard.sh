#!/bin/sh
# Pass steer2.sh and optionally steer1.sh from the same release.
set -eu
dir=$(CDPATH= cd "$(dirname "$0")" && pwd)
guard=$dir/steer-supernosok-guard.sh
patchfile=$dir/steer-supernosok-happ.patch
source=${1:-/opt/zapret-manager-luci/mod/steer2.sh}
source1=${2:-$(dirname "$source")/steer1.sh}
testdir=$(mktemp -d /tmp/nosok-test.XXXXXX)
pid=
cleanup() {
    if [ -n "$pid" ]; then kill "$pid" 2>/dev/null || :; wait "$pid" || :; fi
    rm -rf "$testdir"
}
trap cleanup EXIT
trap 'exit 1' INT TERM HUP
export NOSOK_ROOT=$testdir/root NOSOK_INTERVAL=1 NOSOK_SETTLE=0
export NOSOK_RUNTIME=$NOSOK_ROOT/tmp/zm-nosok-guard
file=$NOSOK_ROOT/opt/zapret-manager-luci/mod/steer2.sh
busy=$NOSOK_ROOT/tmp/zm_update_install.sh
mkdir -p "$(dirname "$file")" "$NOSOK_ROOT/tmp"
file1=$(dirname "$file")/steer1.sh
if grep -q '_st_nosok_srs' "$source1"; then
    patch -s -f -F0 -R -o "$file1" "$source1" "$dir/steer-supernosok-torrent.patch"
else
    cp "$source1" "$file1"
fi
cp "$file1" "$testdir/original1"
if grep -q '_st_nosok_' "$source"; then
    patch -s -f -F0 -R -o "$testdir/original" "$source" "$patchfile"
else
    cp "$source" "$testdir/original"
fi
expect() {
    rc=0
    sh "$guard" "$2" > "$testdir/output" 2>&1 || rc=$?
    if [ "$rc" != "$1" ]; then cat "$testdir/output"; exit 1; fi
}
cp "$testdir/original" "$file"
chmod 755 "$file"
expect 0 check
cmp "$testdir/original" "$file"
cmp "$testdir/original1" "$file1"
expect 0 once
grep -qF '_st_nosok_srs' "$file1"
cp "$file1" "$testdir/patched1"
grep -qF 'Happ/3.26.1' "$file"
[ -x "$file" ]
cmp "$testdir/original" "$NOSOK_RUNTIME/last-steer2.sh"
cmp "$testdir/original1" "$NOSOK_RUNTIME/last-steer1.sh"
cp "$file" "$testdir/patched"
inode=$(ls -i "$file")
expect 0 once
[ "$inode" = "$(ls -i "$file")" ]
cmp "$testdir/patched" "$file"
echo 'PASS check, restore, permissions, idempotence'

sed 's/_st_sub_get()/_renamed_get()/' "$testdir/original" > "$testdir/broken"
cp "$testdir/broken" "$file"
expect 2 once
cmp "$testdir/broken" "$file"
sed 's/Happ\/3.26.1/Happ\/changed/' "$testdir/patched" > "$testdir/partial"
cp "$testdir/partial" "$file"
expect 2 once
cmp "$testdir/partial" "$file"
echo 'PASS incompatible and partially patched modules left unchanged'

cp "$testdir/original" "$file"
NOSOK_SETTLE=2 sh "$guard" once > "$testdir/race.log" 2>&1 &
pid=$!
for i in 1 2 3 4 5 6 7 8 9 10; do
    [ ! -s "$NOSOK_RUNTIME/new" ] || break
    sleep 0.1
done
[ -s "$NOSOK_RUNTIME/new" ]
echo '# upstream edit' >> "$file"
cp "$file" "$testdir/edited"
rc=0; wait "$pid" || rc=$?; pid=
[ "$rc" = 3 ]
cmp "$testdir/edited" "$file"
echo 'PASS concurrent edit preserved'

await_patch() {
    for i in 1 2 3 4 5 6 7 8 9 10; do
        if cmp -s "$file" "$1"; then return 0; fi
        sleep 1
    done
    cat "$testdir/watch.log"; return 1
}
cp "$testdir/original" "$file"
sh "$guard" watch > "$testdir/watch.log" 2>&1 &
pid=$!
await_patch "$testdir/patched"
expect 3 once
touch "$busy"
cp "$testdir/original1" "$file1"
{ echo '# next release'; cat "$testdir/original"; } > "$testdir/release"
{ echo '# next release'; cat "$testdir/patched"; } > "$testdir/expected"
cp "$testdir/release" "$file"
sleep 2
cmp "$testdir/release" "$file"
cmp "$testdir/original1" "$file1"
rm "$busy"
await_patch "$testdir/expected"
cmp "$testdir/patched1" "$file1"
echo 'PASS watcher waits for updater, preserves upstream additions and restores Happ'
