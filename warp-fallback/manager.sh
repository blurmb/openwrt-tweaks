#!/bin/sh
# Foreground Steer service. Only a route change updates the native plugin settings.
set -eu
umask 077
dir=$(CDPATH= cd "$(dirname "$0")" && pwd)
r=/tmp/warp-fallback
sec=/etc/zm-steer/sec
cfg=/etc/warp-fallback/config.json
spec=/etc/steer/spec.json
live=/var/lib/steer/status.json
conf=${STEER_PLUGIN_CONF:-/etc/steer/plugins/conf/warp-fallback}
settings=$conf/settings.json
mkdir -p "$r"
case "${1-}" in
    job)
        dest=$2; proto=$3; idx=$4; path=$5
        tmp="$dest/$proto-$idx-$path"
        "$dir/probe.sh" s2 "$proto" "$idx" "$path" 5 > "$tmp" || :
        mv "$tmp" "$dest/done/"
        exit ;;
    watch|inventory|preview) ;;
    *) exit 2 ;;
esac
inventory() {
    [ -e "$sec/s2/nosok.source" ] && [ -s "$sec/s2/sub.nodes" ] || return 1
    # Steer invalidates status.json on reload and recreates it on demand.
    steer status > /dev/null 2>&1 || return 1
    [ -s "$live" ] || return 1
    hash=$(sha256sum "$sec/s2/sub.txt" | cut -d' ' -f1)
    [ -n "$hash" ] || return 1
    for id in s2 s3 s4 s5 s6 s7 s8; do
        sub=$sec/$id
        [ "$id" = s2 ] || [ -s "$sub/nosok.pool" ] || continue
        [ -s "$sub/sub.nodes" ] || continue
        if [ "$id" != s2 ]; then
            read -r pool expected < "$sub/nosok.pool" || continue
            [ -n "$expected" ] && [ -s "$sub/sub.txt" ] && [ ! -s "$sub/sub.url" ] || continue
            [ "$(sha256sum "$sub/sub.txt" | cut -d' ' -f1)" = "$expected" ] || continue
        fi
        title=$(tr '\t\r\n' '   ' < "$sub/name" | sed 's/ *$//')
        awk -F '\t' -v i="$id" -v t="$title" -v h="$hash" '($2=="vless" || $2=="hysteria2") && $3~/^[0-9]+$/ {print i "\t" t "\t" $2 "\t" $3 "\t" $5 "\t" h}' "$sub/sub.nodes"
    done | jq -Rsc --slurpfile spec "$spec" --slurpfile status "$live" -f "$dir/inventory.jq"
}
if [ "$1" = inventory ]; then inventory; exit; fi
if [ "$1" = preview ]; then
    inventory | jq -c --slurpfile config "$dir/defaults.json" --argjson plan '[{"routes":{}}]' \
        --argjson measure '[{}]' --argjson old '[{"sections":[]}]' --argjson now "$(date +%s)" -f "$dir/policy.jq"
    exit
fi
exec 9>"$r/service.lock"
flock -n 9 || exit 1
echo $$ > "$r/pid"
trap 'exit 0' TERM INT HUP
trap 'rm -f "$r/pid"' EXIT
[ -s "$cfg" ] || exit 2
[ -s "$r/state" ] || echo '{"sections":[],"nodes":[]}' > "$r/state"
[ -s "$r/measure" ] || echo '{}' > "$r/measure"
echo '{"routes":{}}' > "$r/empty"
rm -f "$r/current"
mkdir -p "$conf"
scan() {
    work=$(mktemp -d "$r/scan.XXXXXX")
    trap 'rm -rf "$work"' EXIT
    mkdir "$work/done" || return 1
    ln -s "$work" "$r/current"
    cp "$r/inv" "$work/before"
    jq -r --arg scope "$1" --slurpfile cfg "$cfg" '
        [.sections[] | select(if $scope=="active" then ($cfg[0].modes[.id]=="auto" or $cfg[0].modes[.id]=="fastest") else .id==$scope end) | .key] as $keys |
        ["direct","zmwarp","zmwarp2","zmwarp3"][] as $p |
        .nodes[] | .key as $k | select($scope=="all" or ($keys|index($k))!=null) |
        [.proto,.index,$p] | @tsv' "$work/before" > "$work/jobs"
    if [ -s "$work/jobs" ]; then
        xargs -P 4 -n 3 "$dir/manager.sh" job "$work" < "$work/jobs" || return 1
        jq -sc --argjson now "$(date +%s)" --slurpfile before "$work/before" --slurpfile prev "$r/measure" '
            group_by(.proto+"-"+(.index|tostring)) |
            reduce .[] as $g ($prev[0];
              ($g[0].proto+"-"+($g[0].index|tostring)) as $k |
              if ($g|length)==4 then .[$k]={checked:$now,hash:$before[0].nodes[0].hash,
                paths:([$g[]|{key:.path,value:(if .ok then ([1,.ms]|max) elif (.error=="timeout" or .error=="unreachable") then 0 else null end)}]|from_entries)}
              else . end)' "$work"/done/* > "$work/result" || return 1
        [ "$work" = "$(readlink "$r/current")" ] || return 1
        mv "$work/result" "$r/measure"
    fi
}
reconcile() {
    inventory > "$r/inv.new" && jq -e '.nodes|length>0' "$r/inv.new" >/dev/null || return 1
    mv "$r/inv.new" "$r/inv"
    plan=$settings; [ -s "$plan" ] || plan=$r/empty
    # Check a newly selected server promptly, including a failed manual pin.
    if jq -e --slurpfile old "$r/state" --slurpfile cfg "$cfg" '
        any(.sections[]; . as $s |
          ($cfg[0].modes[.id]=="auto" or $cfg[0].modes[.id]=="fastest") and
          ($s.key!=null and ([$old[0].sections[] | select(.id==$s.id)][0].key != $s.key)))' "$r/inv" >/dev/null; then
        next=0
    fi
    jq -ce --slurpfile config "$cfg" --slurpfile plan "$plan" --slurpfile old "$r/state" \
      --slurpfile measure "$r/measure" --argjson now "$(date +%s)" -f "$dir/policy.jq" "$r/inv" > "$r/next" || return 1
    jq -c '{routes}' "$r/next" > "$r/pending"
    if cmp -s "$plan" "$r/pending"; then mv "$r/next" "$r/state"; return; fi
    [ ! -e /tmp/zm_update_install.sh ] || return 1
    cp "$plan" "$r/rollback"
    cp "$r/pending" "$settings.new" && mv "$settings.new" "$settings" || return 1
    # The settings hash is part of the prepare cache key. The daemon restarts
    # this worker on reload, so publish state before asking for the restart.
    if steer ctl check < "$spec" > "$r/check" 2>&1; then
        cp "$r/state" "$r/previous"
        mv "$r/next" "$r/state"
        logger -t warp-fallback "Steer: $(jq -c '.routes|map_values(.via)' "$settings")"
        if steer reload > "$r/reload" 2>&1; then return; fi
        mv "$r/previous" "$r/state"
    fi
    cp "$r/rollback" "$settings.new" && mv "$settings.new" "$settings"
    logger -t warp-fallback "Steer rejected new routes"
    return 1
}
next=0; check=0; ui=0; worker=
while :; do
    now=$(date +%s)
    if [ "$now" -ge "$ui" ]; then
        "$dir/ui.sh" check || "$dir/ui.sh" apply || :
        ui=$((now+60))
    fi
    if [ -n "$worker" ] && ! kill -0 "$worker" 2>/dev/null; then
        wait "$worker" || logger -t warp-fallback 'Probe error'
        worker=
        rm -f "$r/current"
        check=0
        next=$((now+300))
    fi
    if [ "$now" -ge "$check" ] || [ -e "$r/refresh" ]; then
        rm -f "$r/refresh"
        check=$((now+45))
        if ! reconcile; then
            jq '.error="Не удалось проверить конфигурацию Steer. Проверьте подписку и журнал."' "$r/state" > "$r/err" && mv "$r/err" "$r/state"
        elif jq -e '.sections|any(.count==1 and .failed)' "$r/state" >/dev/null && [ "$next" -gt $((now+20)) ]; then
            next=$((now+20))
        fi
    fi
    if [ -z "$worker" ] && [ -s "$r/inv" ]; then
        scope=
        if [ -f "$r/request" ]; then
            scope=$(cat "$r/request"); rm -f "$r/request"
        elif [ "$now" -ge "$next" ] && jq -e .enabled "$cfg" >/dev/null; then
            scope=active
        fi
        if [ -n "$scope" ]; then
            ( scan "$scope" ) 9>&- 3>&- &
            worker=$!
        fi
    fi
    sleep 2
done
