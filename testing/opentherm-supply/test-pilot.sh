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

# Legacy marker must be a valid root-only file. Preserve its bytes, not
# write permission, when moving from the verified official baseline.
opt=$tmp/opt
backup=$tmp/backup
mkdir "$backup"
archive_legacy_opt
printf '1 100\n' > "$opt"
chmod 600 "$opt"
stat() { if [ "$1" = "-c" ] && [ "$2" = "%u %a" ]; then printf "0 %s\n" "$(command stat -c %a "$3")"; else command stat "$@"; fi; }
    legacy_opt_valid
    archive_legacy_opt
    absent "$opt"
    set -- "$backup"/legacy-opt-in.*
    [ "$#" = 1 ] && [ "$(cat "$1")" = '1 100' ]
rm -f "$opt"
printf 'unsafe\n' > "$opt"
chmod 600 "$opt"
if archive_legacy_opt; then exit 1; fi
[ "$(cat "$opt")" = unsafe ]
rm "$opt"
ln -s "$tmp/source" "$opt"
if archive_legacy_opt; then exit 1; fi
[ -L "$opt" ]
echo "Legacy opt-in validation and preservation tests passed"

# Reboot setup must re-enable monitoring rather than demand a live startup.
actions=$tmp/actions
monit_action() { printf '%s %s\n' "$1" "$2" >> "$actions"; }
sleep_restore=1
restore_monitoring
[ "$sleep_restore" = 0 ]
[ "$(cat "$actions")" = "$(printf 'monitor nlsleepd\nmonitor nestlocal\nmonitor nlclient')" ]
echo "Normal-boot monitoring order test passed"

# Test opt-in creation and refusal to replace an existing file.
rm "$opt"
create_opt_in
[ "$(cat "$opt")" = "1 100" ]
[ "$(command stat -c %a "$opt")" = 600 ]
if create_opt_in; then exit 1; fi
rm "$opt"
ln -s "$tmp/source" "$opt"
if create_opt_in; then exit 1; fi
[ -L "$opt" ]
echo "Opt-in creation and no-overwrite checks passed"

# Test supported public identity and rollback target selection.
daemon=$tmp/live-daemon
printf official > "$tmp/official"
printf public > "$tmp/public"
official=$(hash "$tmp/official")
public_r5=$(hash "$tmp/public")
public_backup=$tmp/public-backup
mkdir "$public_backup"
cp "$tmp/official" "$public_backup/nestlocal"
printf '%s\n' "$official" > "$public_backup/original.sha256"
printf '%s\n' "$stock_native" > "$public_backup/nlclient.sha256"
printf '%s\n' "$public_r5" > "$public_backup/test.sha256"
cp "$tmp/official" "$daemon"
select_baseline
[ "$baseline" = "$official" ]
cp "$tmp/public" "$daemon"
select_baseline
[ "$baseline" = "$public_r5" ]
cp "$tmp/official" "$backup/nestlocal"
record_restore
[ "$vb_restore" = "$public_r5" ] && match "$vb_restore_file" "$public_r5"
printf bad > "$public_backup/test.sha256"
if select_baseline; then exit 1; fi
printf unknown > "$daemon"
if select_baseline; then exit 1; fi
cp "$tmp/official" "$daemon"
select_baseline
record_restore
[ "$vb_restore" = "$official" ] && match "$vb_restore_file" "$official"
echo "Verified baseline detection and rollback-target tests passed"

# Emulate the older Nest gzip: -dc works, -t is not implemented.
printf journal-content > "$tmp/raw"
new_journal_raw=$(hash "$tmp/raw")
new_journal_size=$(wc -c < "$tmp/raw")
gzip -c "$tmp/raw" > "$tmp/one.gz"
gzip -n -c "$tmp/raw" > "$tmp/two.gz"
gzip() {
    case "$1" in
        -dc) command gzip "$@" ;;
        *) return 1 ;;
    esac
}
managed_journal_matches "$tmp/one.gz"
managed_journal_matches "$tmp/two.gz"
# A truncated trailer can emit all expected bytes but must fail on exit status.
dd if="$tmp/one.gz" of="$tmp/truncated.gz" bs=1 count="$(( $(wc -c < "$tmp/one.gz") - 1 ))" 2>/dev/null
if managed_journal_matches "$tmp/truncated.gz"; then exit 1; fi
printf journal-contend > "$tmp/wrong"
command gzip -c "$tmp/wrong" > "$tmp/wrong.gz"
if managed_journal_matches "$tmp/wrong.gz"; then exit 1; fi
printf x >> "$tmp/raw"
command gzip -c "$tmp/raw" > "$tmp/bad.gz"
if managed_journal_matches "$tmp/bad.gz"; then exit 1; fi
dd if=/dev/zero bs=1024 count=128 2>/dev/null | command gzip -c > "$tmp/oversize.gz"
if managed_journal_matches "$tmp/oversize.gz"; then exit 1; fi
ln -s "$tmp/one.gz" "$tmp/link.gz"
if managed_journal_matches "$tmp/link.gz"; then exit 1; fi
echo "Managed journal validation passed without gzip -t (including corrupt, oversized and symlink rejection)"
