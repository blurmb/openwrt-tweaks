#!/bin/sh
set -eu
cd "$(dirname "$0")"
sdk=${S2P:-s2p}
"$sdk" lint plugin
"$sdk" build -unsigned -o dist plugin
"$sdk" verify --unsigned dist/warp-fallback-1.0.0-all.s2p
tar -cf dist/warp-fallback.tar manager.sh defaults.json probe.sh inventory.jq policy.jq ui.js ui.sh ui-rpc install.sh dist/warp-fallback-1.0.0-all.s2p
