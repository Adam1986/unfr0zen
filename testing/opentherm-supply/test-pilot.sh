#!/bin/sh
set -eu
here=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' 0
# Load the production validation/replace helpers, not the device entry point.
sed '/^# Test harness sources only/,$d' "$here/remote-deploy.sh" > "$tmp/functions"
. "$tmp/functions"
printf original > "$tmp/live"
printf candidate > "$tmp/source"
sha=$(hash "$tmp/source")
replace_file "$tmp/source" "$tmp/live" "$sha" 755
match "$tmp/live" "$sha"
printf original > "$tmp/live"
if replace_file "$tmp/source" "$tmp/live" "$(printf x)" 755; then exit 1; fi
[ "$(cat "$tmp/live")" = original ]
rm "$tmp/live.ot-supply.new"
ln -s "$tmp/source" "$tmp/live.ot-supply.new"
if replace_file "$tmp/source" "$tmp/live" "$sha" 755; then exit 1; fi
[ "$(cat "$tmp/live")" = original ]
run=$tmp
no_pending
touch "$run/ot-managed.inflight"
if no_pending; then exit 1; fi
[ -f "$run/ot-managed.inflight" ]
valid_hash "$sha"
if valid_hash 'bad'; then exit 1; fi
echo "Pilot replacement, checksum, symlink and unresolved-command guards passed"
