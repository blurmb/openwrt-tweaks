#!/bin/sh
set -eu
cd "$(dirname "$0")"
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
export STEER_PLUGIN_CONF=$tmp
echo '{"routes":{"zm_vpn4":{"id":"s4","base":"direct","via":"zmwarp3"}}}' > "$tmp/settings.json"
cat > "$tmp/spec" <<'JSON'
{"outputs":{"zmwarp3":{"kind":"interface","device":"zmwarp3"},"zm_vpn4":{"kind":"tunnel","subscription":"/etc/zm-steer/sec/s4/sub.txt","protocol":"vless","on_fail":"drop"}},"rules":[{"torrent":"direct"}]}
JSON
plugin/bin/prepare < "$tmp/spec" | jq -e '.outputs.zm_vpn4.over=="zmwarp3" and .outputs.zm_vpn4.on_fail=="drop" and .rules==[{"torrent":"direct"}]' >/dev/null
jq '.outputs.zm_vpn4.over="zmwarp"' "$tmp/spec" | plugin/bin/prepare | jq -e '.outputs.zm_vpn4.over=="zmwarp"' >/dev/null
jq 'del(.outputs.zmwarp3)' "$tmp/spec" | plugin/bin/prepare | jq -e '.outputs.zm_vpn4.over==null' >/dev/null
echo '{"outputs":{"zmwarp3":{"up":true},"zm_vpn4":{"vless":{"node":"Canada"}}}}' > "$tmp/live"
printf 's2\tvpn\tvless\t3\tCanada\t123\ns4\tAmerica\tvless\t0\tCanada\t123\n' |
    jq -Rsc --slurpfile spec "$tmp/spec" --slurpfile status "$tmp/live" -f inventory.jq > "$tmp/inv"
jq '.outputs.zm_vpn4.nodes=[1]' "$tmp/spec" > "$tmp/pin"
printf 's2\tvpn\tvless\t3\tCanada\t123\ns2\tvpn\tvless\t4\tUSA\t123\ns4\tAmerica\tvless\t0\tCanada\t123\ns4\tAmerica\tvless\t1\tUSA\t123\n' |
    jq -Rsc --slurpfile spec "$tmp/pin" --slurpfile status "$tmp/live" -f inventory.jq |
    jq -e '.sections[0].key=="vless-4"' >/dev/null
echo '{"sections":[],"routes":{}}' > "$tmp/prev"
now=1000
check() {
    jq -c --slurpfile old "$tmp/prev" --slurpfile plan "$tmp/prev" --argjson now "$now" \
      --argjson config "[{\"enabled\":${4:-true},\"modes\":{\"s4\":\"${5:-auto}\"}}]" \
      --argjson measure "[{\"vless-3\":{\"hash\":\"123\",\"checked\":$1,\"paths\":{\"direct\":$2,\"zmwarp3\":100}}}]" \
      -f policy.jq "$tmp/inv" > "$tmp/out"
    jq -e --arg via "$3" '.sections[0].via==$via' "$tmp/out" >/dev/null || { cat "$tmp/out"; exit 1; }
    mv "$tmp/out" "$tmp/prev"
}
check 100 null direct
check 110 0 direct
check 110 0 direct
check 120 0 zmwarp3
check 130 50 zmwarp3
check 140 50 zmwarp3
check 150 50 direct
check 160 500 direct true fastest
check 170 500 zmwarp3 true fastest
check 180 500 direct false
check 190 400 zmwarp3 true zmwarp3
check 200 400 direct true manual
echo 'WARP policy and spec tests OK'
