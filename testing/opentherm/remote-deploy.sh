set -eu
umask 077
die() { echo "ERROR: $*" >&2; exit 1; }
base=/media/scratch/.unfr0zen
target=$base/bin/nestlocal
backup=$base/opentherm-public-backup
stage=
stopping=0
swapped=0
sleep_restore=0
locked=0
lock=$base/opentherm-public.lock
hash() { sha256sum "$1" | awk '{print $1}'; }
running() {
    p=$(cat /var/run/nestlocal.pid 2>/dev/null || true)
    case "$p" in ''|*[!0-9]*) return 1;; esac
    [ "$(readlink "/proc/$p/exe" 2>/dev/null)" = "$target" ] &&
    [ "$(hash "/proc/$p/exe")" = "$1" ]
}
healthy() {
    n=0
    while [ "$n" -lt 30 ]; do
        if running "$1" && monit summary | grep -q "Process 'nestlocal' *Running"; then
            sleep 5
            running "$1" && monit summary | grep -q "Process 'nestlocal' *Running" && return 0
        fi
        n=$((n+1)); sleep 2
    done
    return 1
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
# A successful command means reboot has been scheduled, not that boot
# or integration reconnection has already completed.
schedule_reboot() {
    reboot_log=$base/opentherm-reboot.log
    echo "Scheduling normal thermostat reboot"
    # Restore monitoring before reboot (Monit may persist its state).
    # Keep cleanup armed until the reboot worker has been launched.
    restore_sleep || return 1
    sleep_restore=0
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
    if [ "$rc" -ne 0 ] && [ "$stopping" = 1 ]; then
        echo "Restoring pre-operation daemon" >&2
        if [ "$swapped" = 1 ]; then
            if ! stop_service nestlocal ||
                ! cp -p "$stage/previous" "$stage/restore" ||
                [ "$(hash "$stage/restore")" != "$original" ] ||
                ! mv -f "$stage/restore" "$target"; then
                echo "ROLLBACK FAILED: preserved copy at $stage/previous" >&2
                restore_sleep || true
                if [ "$locked" = 1 ]; then rmdir "$lock" || true; fi
                exit 1
            fi
            sync
        fi
        # Before a swap, do not stop the original again. Wait for Monit
        # to accept a start and verify the original process.
        if ! monit_action start nestlocal || ! healthy "$original"; then
            echo "WARNING: check nestlocal manually; recovery files retained at $stage" >&2
            restore_sleep || true
            if [ "$locked" = 1 ]; then rmdir "$lock" || true; fi
            exit 1
        fi
    fi
    if [ -n "$stage" ] && ! rm -rf "$stage"; then
        echo "WARNING: could not remove staging directory $stage" >&2
        rc=1
    fi
    restore_sleep || rc=1
    if [ "$rc" -ne 0 ]; then
        echo "Check thermostat operation and MQTT/Matter wake after recovery; a normal restart may be needed." >&2
    fi
    if [ "$locked" = 1 ]; then rmdir "$lock" || rc=1; fi
    exit "$rc"
}
trap cleanup 0
trap 'exit 1' HUP INT TERM
[ "$(id -u)" = 0 ] || die "root required"
for tool in sha256sum awk monit readlink mktemp pidof grep nohup reboot; do command -v "$tool" >/dev/null || die "missing $tool"; done
[ "$(uname -m)" = armv7l ] || die "ARMv7 required"
[ -e /sys/bus/platform/devices/0.sensor-mcu-gpios/detect#/value ] || die "Gen 3 hardware not confirmed"
[ -x "$target" ] && [ ! -L "$target" ] || die "expected Gen 3 scratch installation"
[ -f "$base/manifest" ] || die "official scratch manifest required"
version=$(cat /etc/unfr0zen/version)
case "$version" in "unfr0zen v0.6.1"|"unfr0zen 0.6.1"|v0.6.1|0.6.1) ;; *) die "Requires official Unfr0zen v0.6.1, found $version";; esac
[ -x /nestlabs/sbin/nlclient ] || die "nlclient missing"
case "$operation" in install|rollback) ;; *) die "unknown operation";; esac
mkdir -m 700 "$lock" || die "deployment lock exists; check for another deployment or interrupted operation"
locked=1
# Arm cleanup before requesting the stop; Monit actions are asynchronous.
echo "Temporarily stopping sleep (nlsleepd)"
sleep_restore=1
stop_service nlsleepd || die "sleep service did not stop"
echo "Sleep service stopped; continuing deployment"
native=$(hash /nestlabs/sbin/nlclient)
original=$(hash "$target")
stock=$(awk '$2 == "bin/nestlocal" {print $1}' "$base/manifest")
case "$stock" in ''|*[!0-9a-f]*) die "invalid daemon hash in manifest";; esac
[ "${#stock}" = 64 ] || die "invalid daemon hash length"
running "$original" || die "running daemon does not match installed file"
echo "Unfr0zen: $version; native SHA256: $native; daemon SHA256: $original"
verify_backup() {
    [ -d "$backup" ] && [ ! -L "$backup" ] || die "backup directory missing or unsafe"
    for item in nestlocal original.sha256 nlclient.sha256 test.sha256; do
        [ -f "$backup/$item" ] && [ ! -L "$backup/$item" ] || die "backup incomplete: $item"
    done
    [ "$(cat "$backup/original.sha256")" = "$stock" ] || die "backup manifest mismatch"
    [ "$(hash "$backup/nestlocal")" = "$stock" ] || die "backup checksum mismatch"
    [ "$(cat "$backup/nlclient.sha256")" = "$native" ] || die "native executable changed; review manually"
}
if [ "$operation" = rollback ] && [ "$original" = "$stock" ]; then
    healthy "$stock" || die "official daemon not healthy"
    echo "Official daemon already running; no binary changes required"
    schedule_reboot || die "could not schedule reboot; restart thermostat manually"
    exit 0
fi
stage=$(mktemp -d "$base/opentherm-stage.XXXXXX")
cp -p "$target" "$stage/previous"
[ "$(hash "$stage/previous")" = "$original" ] || die "staging backup verification failed"
case "$operation" in
install)
    [ "$original" = "$stock" ] || die "not the official daemon; restore it first"
    if [ -e "$backup" ] || [ -L "$backup" ]; then verify_backup; fi
    cat > "$stage/new"
    [ "$(hash "$stage/new")" = "$expected" ] || die "transfer checksum mismatch"
    chmod 755 "$stage/new"
    if [ ! -e "$backup" ]; then
        mkdir -m 700 "$stage/backup"
        cp -p "$stage/previous" "$stage/backup/nestlocal"
        printf '%s\n' "$original" > "$stage/backup/original.sha256"
        printf '%s\n' "$native" > "$stage/backup/nlclient.sha256"
        printf '%s\n' "$expected" > "$stage/backup/test.sha256"
        [ "$(hash "$stage/backup/nestlocal")" = "$stock" ] || die "persistent backup verification failed"
        mv "$stage/backup" "$backup"
    else
        echo "Reusing verified official backup"
        printf '%s\n' "$expected" > "$stage/test.sha256"
        mv -f "$stage/test.sha256" "$backup/test.sha256"
    fi
    verify_backup
    sync
    ;;
rollback)
    verify_backup
    [ "$(cat "$backup/test.sha256")" = "$original" ] || die "not the installed test build"
    cp -p "$backup/nestlocal" "$stage/new"
    expected=$stock
    ;;
*) die "unknown operation";;
esac
[ "$(hash "$stage/new")" = "$expected" ] || die "candidate checksum mismatch"
stopping=1
echo "Stopping nestlocal"
stop_service nestlocal || die "daemon did not stop"
# Arm restoration before the rename so a signal cannot leave it unarmed.
swapped=1
mv -f "$stage/new" "$target"
sync
echo "Starting nestlocal"
monit_action start nestlocal || die "could not start daemon"
healthy "$expected" || die "daemon failed health check"
[ "$(hash /nestlabs/sbin/nlclient)" = "$native" ] || die "unexpected native binary change"
stopping=0
echo "VERIFIED: $operation; daemon SHA256 $expected"
if [ "$operation" = rollback ]; then
    echo "Official daemon restored. Official updates are available again if the original installation supports them."
fi
echo "Backup retained at $backup"
# The candidate is verified. Do not undo a good binary solely because a
# reboot request fails; report that a manual restart is needed instead.
sync
schedule_reboot || die "daemon verified but reboot could not be scheduled; check Monit and restart manually"
echo "SUCCESS: $operation verified; reboot pending"
