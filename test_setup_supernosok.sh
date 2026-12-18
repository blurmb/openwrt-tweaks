#!/bin/sh
set -eu
dir=$(CDPATH= cd "$(dirname "$0")" && pwd)
export NOSOK_ROOT
NOSOK_ROOT=$(mktemp -d /tmp/nosok-setup.XXXXXX)
trap 'rm -rf "$NOSOK_ROOT"' EXIT
sec=$NOSOK_ROOT/etc/zm-steer/sec
mod=$NOSOK_ROOT/opt/zapret-manager-luci/mod
mkdir -p "$mod" "$sec/s2" "$sec/s7"
printf '_st_nosok_sync() { :; }\n' > "$mod/steer2.sh"
printf '_st_nosok_srs() { :; }\n' > "$mod/steer1.sh"
echo s2 > "$sec/list"
echo vpn > "$sec/s2/kind"
setup() { sh "$dir/setup-supernosok.sh" "$@"; }
echo https://example.org/other > "$sec/s2/sub.url"
if setup happ 2>/dev/null; then exit 1; fi
[ ! -e "$sec/s2/sub.url.happ" ]
: > "$sec/s2/sub.url"
setup happ
[ -f "$sec/s2/sub.url.happ" ]
echo https://sub.supernosok.com/example > "$sec/s2/sub.url"
echo '[{}]' > "$sec/s2/sub.txt"
if setup pools 2>/dev/null; then exit 1; fi
[ ! -e "$sec/s2/nosok.source" ] && [ ! -e "$sec/s3" ] || exit 1
rmdir "$sec/s7"
setup pools
[ "$(wc -l < "$sec/list")" -eq 7 ]
grep -qx torrent "$sec/s8/nosok.pool"
grep -qx direct "$sec/../torrent.mode"
echo 'america checksum' > "$sec/s4/nosok.pool"
setup pools
grep -qx 'america checksum' "$sec/s4/nosok.pool"
if setup services 2>/dev/null; then exit 1; fi
for id in s3 s4 s5; do echo '[{}]' > "$sec/$id/sub.txt"; done
echo other > "$sec/s5/services"
if setup services 2>/dev/null; then exit 1; fi
[ ! -f "$sec/s2/services" ]
grep -qx other "$sec/s5/services"
: > "$sec/s5/services"
setup services
setup services
grep -qx tiktok "$sec/s5/services"
[ ! -e "$sec/s8/services" ]
echo 'PASS pools, conflicts, sample services, repeated setup'
