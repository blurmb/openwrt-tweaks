#!/bin/sh
# fw4 script include. Steer's own helper only edits the stock flow rule.
# Match Zapret Manager's exact variant and preserve its mark and packet checks.
(
    grep -qxE 'direct|block' /etc/zm-steer/torrent.mode 2>/dev/null || exit 0
    chain=$(nft -a -n list chain inet fw4 forward) || exit 1
    handle=$(printf '%s\n' "$chain" | awk '
        $0 ~ /^[ \t]*meta l4proto [{] 6, 17 [}] ct mark & 0x0ff00000 == 0x00000000 ct original packets >= 30 flow add @ft # handle [0-9]+$/ {
            n++; handle=$NF
        }
        END { if (n == 1) print handle }')
    [ -n "$handle" ] || exit 0
    rule="replace rule inet fw4 forward handle $handle meta l4proto { tcp, udp } ct mark & 0x0ff00000 == 0 ct original packets >= 30 ct mark & 0x80000000 == 0 flow add @ft"
    printf '%s\n' "$rule" | nft -c -f - || exit 1
    printf '%s\n' "$rule" | nft -f -
)
