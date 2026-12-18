#!/bin/sh
# One Steer probe. Exit 0: reachable, 1: failed probe, 2: unusable measurement.
# Arguments: section protocol protocol_index route [timeout_seconds]
set -u
umask 077
section=${1-}
proto=${2-}
index=${3-}
route=${4-}
seconds=${5-5}

invalid() {
    echo '{"ok":false,"error":"arguments","ms":null}'
    exit 2
}
case "$#" in 4|5) ;; *) invalid ;; esac
case "$section" in s[2-8]) ;; *) invalid ;; esac
case "$proto" in vless|hysteria2) ;; *) invalid ;; esac
case "$index" in ''|*[!0-9]*|0?*|?????*) invalid ;; esac
case "$route" in direct|zmwarp|zmwarp2|zmwarp3) ;; *) invalid ;; esac
case "$seconds" in [1-9]|1[0-9]|20) ;; *) invalid ;; esac

fail() {
    printf '{"ok":false,"ms":null,"ttfb_ms":null,"handshake_ms":null,"path":"%s","proto":"%s","index":%s,"error":"%s"}\n' \
        "$route" "$proto" "$index" "$1"
    exit "${2-2}"
}

spec=/etc/steer/spec.json
status=/var/lib/steer/status.json
sub=/etc/zm-steer/sec/$section/sub.txt
tool=/usr/sbin/steer-tools
[ -x "$tool" ] && command -v jq >/dev/null || fail tool
[ -s "$sub" ] || fail subscription
dir=$(mktemp -d /tmp/wf-probe.XXXXXX) || fail tmp
pid= timer=
cleanup() {
    [ -z "$timer" ] || kill "$timer" 2>/dev/null
    [ -z "$pid" ] || kill -KILL "$pid" 2>/dev/null
    rm -rf "$dir"
}
trap cleanup EXIT
trap 'exit 2' INT TERM HUP
cd "$dir" || fail tmp

# Only use an active interface with an effective policy route. Catch stale
# status and missing route tables before an unmarked WAN probe can look good.
if [ "$route" != direct ]; then
    mark=$(jq -er --arg r "$route" '.outputs[$r] | select(.up and .device == $r) | .mark' "$status" 2>/dev/null) || fail route
    ip -4 route get 192.0.2.1 mark "$mark" 2>/dev/null | grep -q " dev $route " || fail route
fi

# A separate output avoids inheriting a live output’s over/active-node choice.
# Never pass a subscription URI or credentials on the command line.
jq -ce --arg r "$route" --arg proto "$proto" --arg sub "$sub" '
    select((.outputs | type) == "object" and ($r == "direct" or
        (.outputs[$r].kind == "interface" and .outputs[$r].device == $r)))
    | .outputs.wfprobe = ({kind:"tunnel",protocol:$proto,subscription:$sub,
        ipv6:"off",on_fail:"drop"} + (if $r == "direct" then {} else {over:$r} end))
' "$spec" > spec.json 2>/dev/null || fail spec

# Standalone probes must not inherit the supervised plugin or helper identity.
unset STEER_HELPER_SPEC STEER_SUPD STEER_PLUGIN_ID STEER_PLUGIN_DIR STEER_PLUGIN_CONF STEER_PLUGIN_STATE STEER_EVENT_FD STEER_PLUGIN_VERSION
"$tool" "$proto-probe" wfprobe --node "$index" --timeout "$seconds" --spec "$dir/spec.json" > result.json 2>/dev/null &
pid=$!
# BusyBox on this router has no timeout applet. Bound the total time even
# if a resolver or a second probe stage ignores the native timeout.
(
    sleep "$((seconds + 1))" &
    sleeper=$!
    trap 'kill "$sleeper" 2>/dev/null; exit 0' TERM
    wait "$sleeper" || exit 0
    : > expired
    kill -KILL "$pid" 2>/dev/null
) </dev/null >/dev/null 2>&1 &
timer=$!
wait "$pid" 2>/dev/null
rc=$?
pid=
kill "$timer" 2>/dev/null
wait "$timer" 2>/dev/null
timer=
[ ! -f expired ] || fail timeout 1
[ "$rc" -le 1 ] || fail tool
# The Hysteria2 probe reports only handshake time. Strip hosts, names, error
# details and any other provider-supplied values before returning to the UI.
result=$(jq -ce --arg r "$route" --arg p "$proto" --argjson n "$index" '
    def ms: if type == "number" and . >= 0 then . else null end;
    .results | select(length == 1) | .[0] |
    select(.index == $n and (.ok | type) == "boolean") |
    {ok,path:$r,proto:$p,index:$n,ttfb_ms:(.ttfb_ms|ms),handshake_ms:(.handshake_ms|ms),
     error:(if .ok then null else "unreachable" end)} |
    .ms = (if .ok then (.ttfb_ms // .handshake_ms) else null end) |
    select(.ok == false or .ms != null)
' result.json 2>/dev/null) || fail result
case "$result" in
    '{"ok":true,'*) [ "$rc" -eq 0 ] || fail tool; echo "$result"; exit 0 ;;
    '{"ok":false,'*) echo "$result"; exit 1 ;;
    *) fail result ;;
esac
