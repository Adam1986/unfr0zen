# Pilot only: verified 6.4-8 native image and official v0.6.1 baseline.
# operation, expected, archive_bytes and original_journal are provided by the host.
set -eu
umask 077
die() { echo "ERROR: $*" >&2; exit 1; }
base=/media/scratch/.unfr0zen
native=/nestlabs/sbin/nlclient
daemon=$base/bin/nestlocal
journal=/etc/unfr0zen/nlclient.undo.gz
opt=/etc/nestlocal/opentherm-supply-control
run=/var/run/unfr0zen
backup=$base/opentherm-supply-backup-v061
lock=$base/opentherm-public.lock
stage=
locked=0
sleep_restore=0
stopping=0
mutating=0
verified=0
stock_native=d382a5571fa8d8e83016c7ee3ec7104560ffc4d63f57b041654d16ddfc5db12e
new_native=659aa48b5a4b1c2a2e0b40f2e4633301c1985282959fe91698ade254c0dc13a1
new_journal_raw=a0ee6bcf9b1749f75ed7a10f7cb94e7479b1e14bf480dde9747c051ee9767271
new_journal_size=46371
stock_elf=d28f3e8ec232c4ef122f72ceb1028ddf480a0ad8454677bfc9e818a13cbb7c52
# Exact public r5 artifact 15461899855.
public_r5=5d64c7e6b339cd6f623bb2c4e2292f371ebe87a03e0eeeeabb63b695b30f0926
public_backup=$base/opentherm-public-backup
hash() { sha256sum "$1" | awk '{print $1}'; }
regular() { [ -f "$1" ] && [ ! -L "$1" ]; }
absent() { [ ! -e "$1" ] && [ ! -L "$1" ]; }
match() { regular "$1" && [ "$(hash "$1")" = "$2" ]; }
valid_hash() { case "$1" in ''|*[!0-9a-f]*) return 1;; esac; [ "$(printf '%s' "$1" | wc -c)" -eq 64 ]; }
# Exact journal identity is verified separately; header validates the two endpoints.
journal_matches() {
    regular "$1" || return 1
    header=$(gzip -dc "$1" 2>/dev/null | dd bs=1 count=76 2>/dev/null | od -An -tx1 -v | tr -d ' \n')
    [ "$(printf '%s' "$header" | cut -c1-8)" = 55465031 ] &&
    [ "$(printf '%s' "$header" | cut -c25-88)" = "$stock_elf" ] &&
    [ "$(printf '%s' "$header" | cut -c89-152)" = "$2" ]
}
# Gzip encoding can differ by Windows/.NET version. Pin the exact expanded
# UFP1 bytes, and separately check the compressed transport hash on install.
managed_journal_matches() (
    regular "$1" || return 1
    [ "$(wc -c < "$1")" -le 1048576 ] || return 1
    # The Nest's gzip lacks -t. Decode once, bound the output to one byte
    # beyond the exact reviewed length, and capture gzip's own exit status
    # separately from dd (POSIX sh does not guarantee pipefail).
    mj_tmp=$(mktemp -d /tmp/ot-supply-journal.XXXXXX) || return 1
    trap 'rm -f "$mj_tmp/raw" "$mj_tmp/status"; rmdir "$mj_tmp"' 0
    trap 'exit 1' HUP INT TERM
    (
        if gzip -dc "$1" 2>/dev/null; then
            printf '0\n' > "$mj_tmp/status"
        else
            printf '1\n' > "$mj_tmp/status"
        fi
    ) | dd bs=1 count="$((new_journal_size+1))" of="$mj_tmp/raw" 2>/dev/null || return 1
    [ -f "$mj_tmp/status" ] &&
        [ "$(cat "$mj_tmp/status")" = 0 ] &&
        [ "$(wc -c < "$mj_tmp/raw")" -eq "$new_journal_size" ] &&
        match "$mj_tmp/raw" "$new_journal_raw"
)
no_pending() {
    for entry in ot-managed.inflight ot-managed.arm ot-managed.request; do
        absent "$run/$entry" || return 1
    done
}
# Only a small, root-owned legacy opt-in in the old documented format
# can be retired automatically, and only on a verified official baseline.
legacy_opt_valid() {
    regular "$opt" || return 1
    [ "$(wc -c < "$opt")" -le 64 ] || return 1
    case "$(stat -c '%u %a' "$opt")" in '0 '[0-7]00) ;; *) return 1;; esac
    awk '{for(i=1;i<=NF;i++){n++; if($i !~ /^[0-9]+$/) bad=1; if(n==1) lo=$i+0; if(n==2) hi=$i+0}}
         END {exit !(n==2 && !bad && lo>=1 && hi<=100 && lo<hi)}' "$opt"
}
archive_legacy_opt() {
    absent "$opt" && return 0
    legacy_opt_valid || return 1
    legacy_sha=$(hash "$opt") || return 1
    legacy_copy=$(mktemp "$backup/legacy-opt-in.XXXXXX") || return 1
    cp -p "$opt" "$legacy_copy" && match "$legacy_copy" "$legacy_sha" &&
        match "$opt" "$legacy_sha" || return 1
    sync
    rm "$opt" || return 1
    sync
    echo "Archived previous opt-in at $legacy_copy (not re-enabled on rollback)"
}
running_image() {
    ri_service=$1; ri_path=$2; ri_sha=$3
    set -- $(pidof "$ri_service" 2>/dev/null || true)
    [ "$#" -eq 1 ] && [ "$(readlink "/proc/$1/exe" 2>/dev/null)" = "$ri_path" ] &&
        [ "$(hash "/proc/$1/exe")" = "$ri_sha" ] &&
        monit summary | grep -q "Process '$ri_service' *Running"
}
healthy_pair() {
    hp_native=$1; hp_daemon=$2; hp_count=0
    while [ "$hp_count" -lt 60 ]; do
        if running_image nlclient "$native" "$hp_native" &&
            running_image nestlocal "$daemon" "$hp_daemon" &&
            absent /var/run/unfr0zen-screen.attempt; then
            sleep 5
            running_image nlclient "$native" "$hp_native" &&
                running_image nestlocal "$daemon" "$hp_daemon" &&
                absent /var/run/unfr0zen-screen.attempt && return 0
        fi
        hp_count=$((hp_count+1)); sleep 2
    done
    return 1
}
# Each destination is replaced on its own filesystem; all original files are
# durably backed up before any rename. Never claim a multi-file atomic commit.
replace_file() {
    rf_src=$1; rf_dst=$2; rf_hash=$3; rf_mode=$4
    rf_tmp=$rf_dst.ot-supply.new
    absent "$rf_tmp" || return 1
    cp "$rf_src" "$rf_tmp" && chmod "$rf_mode" "$rf_tmp" &&
        match "$rf_tmp" "$rf_hash" && mv -f "$rf_tmp" "$rf_dst" &&
        match "$rf_dst" "$rf_hash"
}
verify_public_backup() {
    [ -d "$public_backup" ] && [ ! -L "$public_backup" ] || return 1
    match "$public_backup/nestlocal" "$official" &&
        regular "$public_backup/original.sha256" &&
        [ "$(cat "$public_backup/original.sha256")" = "$official" ] &&
        regular "$public_backup/nlclient.sha256" &&
        [ "$(cat "$public_backup/nlclient.sha256")" = "$stock_native" ] &&
        regular "$public_backup/test.sha256" &&
        [ "$(cat "$public_backup/test.sha256")" = "$public_r5" ]
}
select_baseline() {
    baseline=$(hash "$daemon") || return 1
    if [ "$baseline" = "$official" ]; then
        baseline_original=$daemon
        echo "Detected official Unfr0zen v0.6.1"
    elif [ "$baseline" = "$public_r5" ]; then
        verify_public_backup || return 1
        baseline_original=$public_backup/nestlocal
        echo "Detected OpenTherm public testing r5; direct upgrade supported"
    else
        return 1
    fi
}
select_restore() {
    vb_restore=$official
    vb_restore_file=$backup/nestlocal
    if ! absent "$backup/restore.sha256"; then
        regular "$backup/restore.sha256" || return 1
        vb_restore=$(cat "$backup/restore.sha256")
        case "$vb_restore" in
            "$official") ;;
            "$public_r5") vb_restore_file=$backup/public-r5.nestlocal ;;
            *) return 1 ;;
        esac
    fi
    match "$vb_restore_file" "$vb_restore"
}
record_restore() {
    if [ "$baseline" = "$public_r5" ]; then
        if absent "$backup/public-r5.nestlocal"; then
            replace_file "$daemon" "$backup/public-r5.nestlocal" "$public_r5" 755 || return 1
        else
            match "$backup/public-r5.nestlocal" "$public_r5" || return 1
        fi
    fi
    rr_tmp=$(mktemp "$backup/restore.XXXXXX") || return 1
    printf '%s\n' "$baseline" > "$rr_tmp" && mv -f "$rr_tmp" "$backup/restore.sha256" || return 1
    sync
    select_restore && [ "$vb_restore" = "$baseline" ]
}
verify_backup() {
    [ -d "$backup" ] && [ ! -L "$backup" ] || return 1
    regular "$backup/journal.sha256" && regular "$backup/daemon.sha256" && regular "$backup/test.sha256" || return 1
    vb_j=$(cat "$backup/journal.sha256")
    vb_d=$(cat "$backup/daemon.sha256")
    vb_test=$(cat "$backup/test.sha256")
    valid_hash "$vb_j" && valid_hash "$vb_d" && valid_hash "$vb_test" &&
        [ "$vb_d" = "$official" ] &&
        match "$backup/nlclient" "$stock_native" &&
        match "$backup/nestlocal" "$vb_d" &&
        match "$backup/nlclient.undo.gz" "$vb_j" &&
        journal_matches "$backup/nlclient.undo.gz" "$stock_native" && select_restore
}
stop_if_running() {
    sir_service=$1
    if monit summary | grep -q "Process '$sir_service' *Not monitored" &&
        ! pidof "$sir_service" >/dev/null 2>&1; then return 0; fi
    stop_service "$sir_service"
}
# Mode-4 heartbeat is 4 little-endian u32s: magic, pid, time, mode.
worker_ready() {
    wr_attempt=0
    while [ "$wr_attempt" -lt 5 ]; do
        if regular "$run/ot-supply.ready"; then
            set -- $(od -An -tu4 -v "$run/ot-supply.ready")
            if [ "$#" -eq 4 ] && [ "$1" = 827479127 ] && [ "$4" = 4 ] &&
                [ "$2" = "$(pidof nlclient)" ]; then
                wr_now=$(date +%s)
                if [ "$3" -le "$wr_now" ] && [ "$((wr_now-$3))" -le 6 ]; then return 0; fi
            fi
        fi
        wr_attempt=$((wr_attempt+1)); sleep 2
    done
    return 1
}
postboot_checks() {
    pc_try=0
    while [ "$pc_try" -lt 5 ]; do
        if running_image nlclient "$native" "$new_native" &&
            running_image nestlocal "$daemon" "$vb_test" &&
            monit summary | grep -q "Process 'nlsleepd' *Running" &&
            absent /var/run/unfr0zen-screen.attempt; then
            if worker_ready && running_image nlclient "$native" "$new_native" &&
                running_image nestlocal "$daemon" "$vb_test" &&
                absent /var/run/unfr0zen-screen.attempt; then return 0; fi
        fi
        pc_try=$((pc_try+1)); sleep 2
    done
    return 1
}
create_opt_in() {
    absent "$opt" || return 1
    ci_tmp=$(mktemp "$opt.new.XXXXXX") || return 1
    if ! printf '1 100\n' > "$ci_tmp" || ! chmod 600 "$ci_tmp" ||
        ! ln "$ci_tmp" "$opt"; then rm -f "$ci_tmp"; return 1; fi
    rm -f "$ci_tmp"
    legacy_opt_valid && [ "$(cat "$opt")" = "1 100" ]
}
restore_original() {
    verify_backup || return 1
    stop_if_running nestlocal && stop_if_running nlclient || return 1
    # Do not erase an unresolved native command, even in recovery.
    no_pending || return 1
    for f in "$native" "$daemon" "$journal"; do
        [ ! -L "$f.ot-supply.new" ] || return 1
        rm -f "$f.ot-supply.new" || return 1
    done
    # Only our own opt-in is present during a managed operation.
    [ ! -L "$opt" ] || return 1
    rm -f "$opt" || return 1
    replace_file "$backup/nlclient" "$native" "$stock_native" 755 &&
    replace_file "$backup/nlclient.undo.gz" "$journal" "$vb_j" 600 &&
    replace_file "$vb_restore_file" "$daemon" "$vb_restore" 755 || return 1
    sync
    match "$native" "$stock_native" && match "$daemon" "$vb_restore" &&
        match "$journal" "$vb_j" && absent "$opt"
}
# Monit actions are asynchronous and serialized globally.
monit_action() {
    action=$1
    service=$2
    attempt=0
    while [ "$attempt" -lt 60 ]; do
        if message=$(monit "$action" "$service" 2>&1); then
            [ -z "$message" ] || printf '%s\n' "$message"
            return 0
        fi
        case "$message" in
            *"Other action already in progress"*)
                if [ "$attempt" = 0 ]; then
                    echo "Monit busy; waiting to $action $service"
                fi
                ;;
            *) printf '%s\n' "$message" >&2; return 1 ;;
        esac
        attempt=$((attempt+1))
        sleep 1
    done
    echo "Monit remained busy: could not $action $service" >&2
    return 1
}
stop_service() {
    service_to_stop=$1
    monit_action stop "$service_to_stop" || return 1
    wait_count=0
    while [ "$wait_count" -lt 60 ]; do
        if monit summary | grep -q "Process '$service_to_stop' *Not monitored" &&
            ! pidof "$service_to_stop" >/dev/null 2>&1; then
            return 0
        fi
        wait_count=$((wait_count+1))
        sleep 1
    done
    echo "Service did not stop: $service_to_stop" >&2
    return 1
}
restore_sleep() {
    [ "$sleep_restore" = 1 ] || return 0
    echo "Restoring normal sleep (nlsleepd)"
    if monit_action start nlsleepd; then
        return 0
    fi
    echo "WARNING: run monit start nlsleepd manually after checking deployment status" >&2
    return 1
}
# Capture evidence before rollback or reboot; never remove native screen guards.
capture_diagnostics() {
    cd_dir=$1
    [ -d "$cd_dir" ] && [ ! -L "$cd_dir" ] || return 1
    cd_log=$(mktemp "$cd_dir/startup-diagnostics.XXXXXX") || return 1
    {
        date
        monit summary
        for svc in nlclient nestlocal nlsleepd; do
            echo "---- $svc ----"
            for pid in $(pidof "$svc" 2>/dev/null); do
                readlink "/proc/$pid/exe" || true
                sha256sum "/proc/$pid/exe" || true
            done
        done
        sha256sum "$native" "$daemon" "$journal" || true
        ls -lah "$run" /var/run/unfr0zen-screen* 2>/dev/null || true
        if regular "$run/ot-supply.ready"; then od -An -tu4 -v "$run/ot-supply.ready"; fi
        tail -120 /media/log/messages 2>/dev/null || true
        tail -80 /media/log/nlclient 2>/dev/null || true
    } > "$cd_log" 2>&1
    echo "Diagnostic snapshot: $cd_log"
}
# Monit preserves monitoring state. Re-enable its monitoring in normal
# boot order, but do not require the applications to start in this SSH
# session with nlsleepd stopped. The next boot is a separate health gate.
restore_monitoring() {
    monit_action monitor nlsleepd || return 1
    sleep_restore=0
    monit_action monitor nestlocal && monit_action monitor nlclient
}
# A successful command means reboot has been scheduled, not that boot
# or integration reconnection has already completed.
schedule_reboot() {
    reboot_log=$base/opentherm-reboot.log
    echo "Scheduling normal thermostat reboot"
    # Re-enable monitoring, not a synchronous live restart.
    restore_monitoring || return 1
    # Delay only to let the SSH command return its exit status. Never use -f.
    nohup sh -c '
        sleep 3
        sync
        if ! reboot; then
            echo "Automatic reboot failed; restart the thermostat manually." >&2
            exit 1
        fi
    ' </dev/null >"$reboot_log" 2>&1 &
    reboot_pid=$!
    kill -0 "$reboot_pid" 2>/dev/null || return 1
    echo "Reboot scheduled; SSH will disconnect. Verify normal operation after boot."
}

cleanup() {
    rc=$?
    trap - 0 HUP INT TERM
    if [ "$rc" -ne 0 ] && [ "$stopping" = 1 ] && [ "$verified" = 0 ]; then
        echo "Operation failed; capturing diagnostics before recovery" >&2
        if [ -d "$backup" ] && [ ! -L "$backup" ]; then capture_diagnostics "$backup" || true; fi
        if [ "$mutating" = 1 ]; then
            if ! restore_original; then
                echo "RECOVERY FAILED: preserve $backup and $stage; lock retained at $lock. Use local recovery." >&2
                restore_sleep || true
                exit 1
            fi
            echo "Previous baseline files restored and verified on disk; normal reboot required for process verification." >&2
        else
            echo "No binary replacements made; normal reboot required after service stop." >&2
        fi
        if ! schedule_reboot; then
            echo "Recovery files retained; monitoring/reboot request failed. Keep lock and use local recovery." >&2
            restore_sleep || true
            exit 1
        fi
        echo "Recovery reboot scheduled; verify restored baseline after boot. Lock retained for review." >&2
        exit "$rc"
    fi
    restore_sleep || rc=1
    if [ "$rc" -eq 0 ] && [ -n "$stage" ]; then rm -rf "$stage" || rc=1; fi
    if [ "$locked" = 1 ]; then rmdir "$lock" || rc=1; fi
    [ "$rc" -eq 0 ] || echo "Check Monit and local thermostat operation before retrying. A normal restart may be necessary." >&2
    exit "$rc"
}
# Test harness sources only the functions above.
trap cleanup 0
trap 'exit 1' HUP INT TERM
[ "$(id -u)" = 0 ] && [ "$(uname -m)" = armv7l ] || die "root on ARMv7 required"
[ -e /sys/bus/platform/devices/0.sensor-mcu-gpios/detect#/value ] || die "Gen 3 not confirmed"
for tool in sha256sum awk monit readlink mktemp pidof grep nohup reboot tar gzip dd od cut tr wc stat ln; do command -v "$tool" >/dev/null || die "missing $tool"; done
case "$(cat /etc/unfr0zen/version)" in "unfr0zen v0.6.1"|"unfr0zen 0.6.1"|v0.6.1|0.6.1) ;; *) die "official v0.6.1 required";; esac
for d in "$base" "$base/bin" /etc/unfr0zen /etc/nestlocal /nestlabs/sbin; do
    [ -d "$d" ] && [ ! -L "$d" ] || die "unsafe directory $d"
done
for f in "$native" "$daemon" "$journal"; do
    regular "$f" && absent "$f.ot-supply.new" || die "unsafe live or staging file $f"
    if awk -v p="$f" '$5==p {found=1} END {exit !found}' /proc/self/mountinfo; then die "mounted file $f"; fi
done
awk '$2=="/" && $4 ~ /(^|,)rw(,|$)/ {ok=1} END {exit !ok}' /proc/mounts || die "root must already be writable"
official=$(awk '$2=="bin/nestlocal" {print $1}' "$base/manifest")
valid_hash "$official" || die "invalid official daemon manifest"
case "$operation" in install|rollback|verify|enable) ;; *) die "unknown operation";; esac
if [ "$operation" = verify ] || [ "$operation" = enable ]; then
    # Read-only, after a normal boot. Do not stop sleep, enable writes, or
    # modify backups. A short lived SSH session is enough for a snapshot.
    if [ "$operation" = enable ]; then
        mkdir -m 700 "$lock" || die "deployment/recovery lock present"
        locked=1
    else
        absent "$lock" || die "deployment/recovery lock present"
    fi
    verify_backup || die "verified pilot backup not found"
    match "$native" "$new_native" && match "$daemon" "$vb_test" &&
        managed_journal_matches "$journal" || die "managed files do not match the recorded pilot"
    if [ "$operation" = enable ]; then
        absent "$opt" || die "already enabled or unknown opt-in; do not overwrite"
    elif ! absent "$opt"; then
        legacy_opt_valid && [ "$(cat "$opt")" = "1 100" ] || die "unknown opt-in"
    fi
    no_pending || die "unresolved supply command"
    monit summary
    echo "Verified managed native and daemon files and journal."
    # A transient Monit PID-changed status must settle to Running. Do not
    # accept a different executable or an unstable process.
    postboot_checks || die "postboot services or worker not verified; leave writes unchanged"
    if [ "$operation" = enable ]; then
        # Confirm OpenTherm and whole-degree native setting before opt-in.
        grep -q 'key="heatlinkheat" value="opentherm"' /media/user-config/settings.config || die "OpenTherm not configured"
        awk '/<s key="supplytemp" value="/ {v=$0; sub(/^.*<s key="supplytemp" value="/,"",v); sub(/".*$/,"",v); n++; if(v ~ /^[0-9]+$/ && v%65536==0 && v/65536>=1 && v/65536<=100) ok++}
             END {exit !(n==1 && ok==1)}' /media/user-config/settings.config || die "invalid current native maximum supply setting"
        no_pending && absent /var/run/unfr0zen-screen.attempt || die "native state changed"
        create_opt_in || die "could not create opt-in without overwriting"
        sync
        echo "Write opt-in created. No temperature command sent; no binaries replaced."
        # All services are already monitored and running; no live restart.
        schedule_reboot || die "opt-in saved; normal manual reboot required"
        echo "ENABLE VERIFIED ON DISK: normal reboot pending"
    elif absent "$opt"; then
        echo "POSTBOOT VERIFIED: read-only pilot, worker live, supply writes remain disabled"
    else
        echo "POSTBOOT VERIFIED: worker live, write opt-in present; verify HA readiness"
    fi
    exit 0
fi
mkdir -m 700 "$lock" || die "deployment or recovery lock exists; investigate before retrying"
locked=1
no_pending || die "unresolved supply command; preserve runtime evidence and review locally"
case "$operation" in
install)
    absent /var/run/unfr0zen-screen.attempt || die "screen startup guard present"
    valid_hash "$expected" && valid_hash "$original_journal" && valid_hash "$managed_journal" || die "invalid transfer hashes"
    match "$native" "$stock_native" &&
        match "$journal" "$original_journal" && journal_matches "$journal" "$stock_native" ||
        die "requires exact reviewed native baseline and matching journal"
    select_baseline || die "unsupported daemon or missing verified public-test backup; restore official first"
    if ! absent "$opt"; then
        legacy_opt_valid || die "unrecognised or unsafe existing opt-in; review manually"
        echo "Legacy opt-in found on official baseline; will archive it after verified backup and service stop."
    fi
    grep -q 'key="heatlinkheat" value="opentherm"' /media/user-config/settings.config || die "OpenTherm not configured"
    # Never change the configured temperature during installation.
    awk -v lo=1 -v hi=100 '
      /<s key="supplytemp" value="/ {v=$0; sub(/^.*<s key="supplytemp" value="/,"",v); sub(/".*$/,"",v); n++; if(v ~ /^[0-9]+$/ && v%65536==0 && v/65536>=lo && v/65536<=hi) ok++}
      END {exit !(n==1 && ok==1)}' /media/user-config/settings.config ||
        die "current Pro Setup maximum must be a whole degree within the native 1-100 C range"
    ;;
rollback)
    verify_backup || die "verified supply rollback backup not found"
    if match "$native" "$stock_native" && match "$daemon" "$vb_restore" &&
        match "$journal" "$vb_j" && absent "$opt"; then
        healthy_pair "$stock_native" "$vb_restore" || die "restored software not healthy"
        echo "Already rolled back; no changes required"
        exit 0
    fi
    match "$native" "$new_native" && managed_journal_matches "$journal" &&
        match "$daemon" "$vb_test" && { regular "$opt" || absent "$opt"; } ||
        die "not the recorded managed installation; use local recovery"
    ;;
esac
echo "Temporarily stopping sleep"
sleep_restore=1
stop_service nlsleepd || die "sleep did not stop"
case "$operation" in
install)
    healthy_pair "$stock_native" "$baseline" || die "baseline services not healthy"
    case "$archive_bytes" in ''|*[!0-9]*) die "invalid archive length";; esac
    [ "$archive_bytes" -gt 0 ] && [ "$archive_bytes" -le 67108864 ] || die "invalid archive size"
    scratch_free=$(df -k "$base" | awk 'NR==2 {print $4}')
    [ "$scratch_free" -ge "$(( (2*archive_bytes+1023)/1024 + 5120 + 8192 ))" ] || die "insufficient scratch space for staging and backup"
    stage=$(mktemp -d "$base/opentherm-supply-stage.XXXXXX")
    # Archive is built locally from three fixed files, never extracted into /.
    cat > "$stage/input.tar"
    [ "$(wc -c < "$stage/input.tar")" -eq "$archive_bytes" ] || die "transfer size mismatch"
    [ "$(tar -tf "$stage/input.tar")" = "$(printf 'nlclient.candidate\nnlclient.undo.gz\nnestlocal-armv7')" ] || die "unexpected archive members"
    mkdir "$stage/files"
    tar -xf "$stage/input.tar" -C "$stage/files"
    match "$stage/files/nlclient.candidate" "$new_native" || die "staged native executable checksum mismatch"
    match "$stage/files/nlclient.undo.gz" "$managed_journal" || die "staged compressed journal checksum mismatch"
    managed_journal_matches "$stage/files/nlclient.undo.gz" || die "staged journal decompression, length or expanded checksum mismatch"
    journal_matches "$stage/files/nlclient.undo.gz" "$new_native" || die "staged journal firmware identifiers mismatch"
    match "$stage/files/nestlocal-armv7" "$expected" || die "staged Nestlocal daemon checksum mismatch"
    echo "Staged native executable, rollback journal and daemon verified."
    rm "$stage/input.tar"
    # Leave conservative space for staging one native image on root.
    root_free=$(df -k / | awk 'NR==2 {print $4}')
    [ "$root_free" -ge 12000 ] || die "insufficient root staging space"
    if absent "$backup"; then
        mkdir "$stage/backup"
        cp -p "$native" "$stage/backup/nlclient"
        cp -p "$baseline_original" "$stage/backup/nestlocal"
        cp -p "$journal" "$stage/backup/nlclient.undo.gz"
        printf '%s\n' "$original_journal" > "$stage/backup/journal.sha256"
        printf '%s\n' "$official" > "$stage/backup/daemon.sha256"
        printf '%s\n' "$expected" > "$stage/backup/test.sha256"
        match "$stage/backup/nlclient" "$stock_native" &&
            match "$stage/backup/nestlocal" "$official" &&
            match "$stage/backup/nlclient.undo.gz" "$original_journal" || die "backup checksum mismatch"
        sync
        mv "$stage/backup" "$backup"
        sync
    else
        verify_backup || die "existing backup invalid"
        [ "$vb_j" = "$original_journal" ] || die "original journal differs from recorded backup; do not overwrite"
    fi
    verify_backup || die "backup validation failed"
    ;;
rollback)
    # A broken managed startup must not prevent restoring verified originals.
    echo "Restoring verified baseline, even if managed services are unhealthy."
    ;;
esac
stopping=1
stop_if_running nestlocal || die "daemon did not stop"
no_pending || die "command arrived before stop; nothing replaced"
stop_if_running nlclient || die "native client did not stop"
no_pending || die "native transaction appeared; nothing replaced"
case "$operation" in
install)
    match "$native" "$stock_native" && match "$daemon" "$baseline" &&
        match "$journal" "$original_journal" || die "baseline changed during preparation"
    if [ "$baseline" = "$public_r5" ]; then verify_public_backup || die "public backup changed"; fi
    record_restore || die "could not record previous verified daemon"
    verify_backup && [ "$vb_restore" = "$baseline" ] || die "rollback target verification failed"
    # Only on this exact restored native/daemon baseline, with the original
    # backup and previous rollback target verified, may a new test daemon
    # identity be recorded. Never overwrite original recovery files.
    if [ "$vb_test" != "$expected" ]; then
        test_tmp=$(mktemp "$backup/test.XXXXXX")
        printf '%s\n' "$expected" > "$test_tmp"
        mv -f "$test_tmp" "$backup/test.sha256"
        sync
        verify_backup && [ "$vb_test" = "$expected" ] || die "updated test identity not verified"
    fi
    archive_legacy_opt || die "could not safely archive existing opt-in"
    absent "$opt" || die "opt-in unexpectedly present"
    mutating=1
    replace_file "$stage/files/nlclient.candidate" "$native" "$new_native" 755 || die "native replacement failed"
    replace_file "$stage/files/nlclient.undo.gz" "$journal" "$managed_journal" 600 || die "journal replacement failed"
    replace_file "$stage/files/nestlocal-armv7" "$daemon" "$expected" 755 || die "daemon replacement failed"
    sync
    # Runtime readiness guards still gate all native writes.
    match "$native" "$new_native" && match "$daemon" "$expected" &&
        managed_journal_matches "$journal" && absent "$opt" || die "installed file verification failed"
    no_pending || die "unexpected pending command"
    create_opt_in || die "could not create write opt-in"
    sync
    echo "Managed files and opt-in verified; writes require native readiness after startup."
    ;;
rollback)
    mutating=1
    restore_original || die "official restoration failed"
    ;;
esac
verified=1
stopping=0
echo "VERIFIED: $operation; backup retained at $backup"
sync
schedule_reboot || die "verified files installed; normal reboot could not be scheduled"
echo "FILES VERIFIED: $operation; reboot pending. Verify physical thermostat and integration after boot."
