#!/bin/sh
# Run from the extracted bundle on OpenWrt.
set -eu
umask 077
cd "$(dirname "$0")"
dir=/usr/libexec/warp-fallback
cfg=/etc/warp-fallback
pkg=dist/warp-fallback-1.0.0-all.s2p
[ -s "$pkg" ] && [ -s /etc/steer/spec.json ] && [ -e /etc/zm-steer/sec/s2/nosok.source ] || {
    echo 'Нужны пакет .s2p, рабочая конфигурация Steer и подписка s2 с маркером nosok.source.' >&2
    exit 1
}
[ ! -e /tmp/zm_update_install.sh ] || exit 1
for prog in jq flock steer steer-tools ip xargs; do command -v "$prog" >/dev/null; done
sh manager.sh inventory | jq -e '(.sections|length)>0 and (.warp|length)>0' >/dev/null
for f in manager.sh probe.sh ui.sh ui-rpc; do sh -n "$f"; done
mkdir -p "$cfg" "$dir"
[ -s "$cfg/config.json" ] || cp defaults.json "$cfg/config.json"
for f in manager.sh probe.sh ui.sh ui.js ui-rpc defaults.json inventory.jq policy.jq; do
    cp "$f" "$dir/$f.new"
    case "$f" in *.sh|ui-rpc) chmod 755 "$dir/$f.new" ;; *) chmod 644 "$dir/$f.new" ;; esac
    mv "$dir/$f.new" "$dir/$f"
done
steer plugin install --file "$PWD/$pkg" --unsigned
"$dir/ui.sh" apply
steer plugin list | grep '^warp-fallback '
