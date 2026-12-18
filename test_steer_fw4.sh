#!/bin/sh
# Run offline against the Steer helper. No live nftables, UCI or service calls.
set -eu
dir=$(CDPATH= cd "$(dirname "$0")" && pwd)
src=${1:-/usr/lib/steer/fw4-torrent}
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
patchfile=$dir/steer-supernosok-fw4.patch
if grep -q '# zm-nosok-guard:' "$src"; then
    patch -s -f -F0 -R -o "$tmp/original" "$src" "$patchfile"
else
    cp "$src" "$tmp/original"
fi
patch -s -f -F0 -o "$tmp/patched" "$tmp/original" "$patchfile"
sh -n "$tmp/patched"
# Only exercise the helper's rule() function, with a fake nft binary.
sed '/^owned_section()/,$d' "$tmp/patched" > "$tmp/lib"
echo 'rule "$1"' >> "$tmp/lib"
cat > "$tmp/nft" <<'NFT'
#!/bin/sh
case "$*" in
    '-a -n list chain inet fw4 forward') cat "$fixture" ;;
    '-f -') cat > "$writes" ;;
    *) exit 1 ;;
esac
NFT
chmod +x "$tmp/nft"
export PATH="$tmp:$PATH" fixture="$tmp/chain" writes="$tmp/writes"
check() {
    : > "$writes"
    rc=0
    sh "$tmp/lib" "$1" || rc=$?
    [ "$rc" = "$2" ] && [ ! -s "$writes" ] || {
        echo "Unexpected $1 result: $rc (expected $2)" >&2
        cat "$fixture" "$writes" >&2
        exit 1
    }
}
proto='meta l4proto { 6, 17 }'
zm="$proto ct mark & 0x0ff00000 == 0x00000000 ct original packets >= 30"
slow='ct mark & 0x80000000 == 0x00000000'
flow='flow add @ft # handle 1569'
echo "$zm $slow $flow" > "$fixture"
check status 0
check enable 0
check disable 0
echo "$zm $flow" > "$fixture"
check status 12
check enable 12
echo "$zm ct mark & 0x40000000 == 0 $flow" > "$fixture"
check status 12
echo "$zm ct mark & 0x80000000 != 0 $flow" > "$fixture"
check status 12
printf '%s\n' "$zm $slow $flow" "$proto flow add @ft # handle 2000" > "$fixture"
check status 12
check enable 12
echo "$proto $slow $flow" > "$fixture"
check status 0
echo "$proto $flow" > "$fixture"
check status 12
sh "$tmp/lib" enable
grep -q '^replace rule inet fw4 forward handle 1569 ct mark & 0x80000000 == 0 .*flow offload @ft' "$writes"
: > "$fixture"
check status 11
echo 'PASS guarded, unguarded, wrong bit, inverted, duplicate, stock and disabled offload'
