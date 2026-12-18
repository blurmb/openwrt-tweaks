#!/bin/sh
# Local, offline smoke tests. Uses the same jq filters as OpenWrt.
set -eu
dir=$(CDPATH= cd "$(dirname "$0")" && pwd)
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
cd "$tmp"
export PATH="$tmp:$PATH"
sed -e "s|^spec=.*|spec=$tmp/live|" -e "s|^status=.*|status=$tmp/status|" \
    -e "s|^sub=.*|sub=$tmp/sub|" -e "s|^tool=.*|tool=$tmp/tool|" \
    -e "s|mktemp -d /tmp/|mktemp -d $tmp/|" "$dir/../probe.sh" > run
echo test > sub
echo '{"outputs":{"zmwarp":{"kind":"interface","device":"zmwarp"},"wfprobe":{"over":"old"}}}' > live
echo '{"outputs":{"zmwarp":{"up":true,"device":"zmwarp","mark":"0x200000"}}}' > status
cat > ip <<'MOCK'
#!/bin/sh
echo "192.0.2.1 dev ${DEVICE-zmwarp} src 127.0.0.1"
MOCK
cat > tool <<'MOCK'
#!/bin/sh
jq -e --arg r "$EXPECTED" '.outputs.wfprobe | (.over // "direct") == $r and .on_fail == "drop"' "$8" >/dev/null || exit 3
case "$MODE" in
    timeout) exec sleep 15 ;;
    malformed) echo "not valid json"; exit 1 ;;
    failed) echo '{"results":[{"index":0,"ok":false,"why":"secret"}]}'; exit 1 ;;
    normal) echo '{"results":[{"index":0,"ok":true,"ttfb_ms":56,"handshake_ms":102,"name":"secret"}]}' ;;
    hy2) echo '{"results":[{"index":0,"ok":true,"ttfb_ms":-1,"handshake_ms":123}]}' ;;
esac
MOCK
chmod +x tool ip
run_test() {
    expected=$1; filter=$2; shift 2
    rc=0
    sh run "$@" > output || rc=$?
    [ "$rc" = "$expected" ] && jq -e "$filter" output >/dev/null && ! grep -q secret output || {
        echo "Test failed for $*, rc=$rc" >&2
        cat output >&2
        exit 1
    }
    [ -z "$(find . -name 'wf-probe.*')" ]
}
export EXPECTED=direct MODE=normal
run_test 0 '.ok and .ms==56' s2 vless 0 direct
EXPECTED=zmwarp MODE=hy2 run_test 0 '.ok and .ms==123 and .ttfb_ms==null' s8 hysteria2 0 zmwarp
DEVICE=eth0 run_test 2 '.error=="route"' s2 vless 0 zmwarp
MODE=failed run_test 1 '.error=="unreachable" and .ms==null' s2 vless 0 direct
MODE=malformed run_test 2 '.error=="result"' s2 vless 0 direct
MODE=timeout run_test 1 '.error=="timeout"' s2 vless 0 direct 1
run_test 2 '.error=="arguments"' s2 vless 01 direct
run_test 2 '.error=="arguments"' s2 vless 0 direct 0
run_test 2 '.error=="arguments"' ../s2 vless 0 direct
run_test 2 '.error=="arguments"' s2 vless 0 'zmwarp;'
echo 'Probe tests passed'
