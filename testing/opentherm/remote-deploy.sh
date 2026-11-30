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
restore_sleep() {
    [ "$sleep_restore" = 1 ] || return 0
    echo "Restoring normal sleep (nlsleepd)"
    n=0
    while [ "$n" -lt 10 ]; do
        if monit start nlsleepd; then
            return 0
        fi
        n=$((n+1)); sleep 1
    done
    echo "WARNING: run monit start nlsleepd manually after checking deployment status" >&2
    return 1
}
cleanup() {
    rc=$?
    trap - 0 HUP INT TERM
    if [ "$rc" -ne 0 ] && [ "$stopping" = 1 ]; then
        echo "Restoring pre-operation daemon" >&2
        monit stop nestlocal || true
        if [ "$swapped" = 1 ]; then
            if ! cp -p "$stage/previous" "$stage/restore" || ! mv -f "$stage/restore" "$target"; then
                echo "ROLLBACK FAILED: preserved copy at $stage/previous" >&2
                restore_sleep || true
                exit 1
            fi
        fi
        monit start nestlocal || true
        healthy "$original" || echo "WARNING: check nestlocal manually" >&2
    fi
    if [ -n "$stage" ] && ! rm -rf "$stage"; then
        echo "WARNING: could not remove staging directory $stage" >&2
        rc=1
    fi
    restore_sleep || rc=1
    exit "$rc"
}
trap cleanup 0
trap 'exit 1' HUP INT TERM
[ "$(id -u)" = 0 ] || die "root required"
for tool in sha256sum awk monit readlink mktemp pidof grep; do command -v "$tool" >/dev/null || die "missing $tool"; done
[ "$(uname -m)" = armv7l ] || die "ARMv7 required"
[ -e /sys/bus/platform/devices/0.sensor-mcu-gpios/detect#/value ] || die "Gen 3 hardware not confirmed"
[ -x "$target" ] && [ ! -L "$target" ] || die "expected Gen 3 scratch installation"
[ -f "$base/manifest" ] || die "official scratch manifest required"
version=$(cat /etc/unfr0zen/version)
case "$version" in "unfr0zen v0.6.1"|v0.6.1) ;; *) die "Requires official Unfr0zen v0.6.1, found $version";; esac
[ -x /nestlabs/sbin/nlclient ] || die "nlclient missing"
# Arm cleanup before requesting the stop; Monit actions are asynchronous.
echo "Temporarily stopping sleep (nlsleepd)"
sleep_restore=1
monit stop nlsleepd || die "could not request sleep stop"
n=0
while :; do
    if monit summary | grep -q "Process 'nlsleepd' *Not monitored" && ! pidof nlsleepd >/dev/null 2>&1; then
        break
    fi
    n=$((n+1))
    [ "$n" -lt 60 ] || die "sleep service did not stop"
    sleep 1
done
echo "Sleep service stopped; continuing deployment"
native=$(hash /nestlabs/sbin/nlclient)
original=$(hash "$target")
stock=$(awk '$2 == "bin/nestlocal" {print $1}' "$base/manifest")
[ -n "$stock" ] || die "daemon absent from manifest"
running "$original" || die "running daemon does not match installed file"
echo "Unfr0zen: $version; native SHA256: $native; daemon SHA256: $original"
stage=$(mktemp -d "$base/opentherm-stage.XXXXXX")
cp -p "$target" "$stage/previous"
[ "$(hash "$stage/previous")" = "$original" ] || die "staging backup verification failed"
case "$operation" in
install)
    [ "$original" = "$stock" ] || die "not the official daemon; restore it first"
    [ ! -e "$backup" ] || die "backup already exists; preserve it and review before reinstalling"
    cat > "$stage/new"
    [ "$(hash "$stage/new")" = "$expected" ] || die "transfer checksum mismatch"
    chmod 755 "$stage/new"
    mkdir -m 700 "$backup"
    cp -p "$stage/previous" "$backup/nestlocal"
    printf '%s\n' "$original" > "$backup/original.sha256"
    printf '%s\n' "$native" > "$backup/nlclient.sha256"
    printf '%s\n' "$expected" > "$backup/test.sha256"
    [ "$(hash "$backup/nestlocal")" = "$stock" ] || die "persistent backup verification failed"
    ;;
rollback)
    [ -f "$backup/nestlocal" ] || die "backup missing"
    [ "$(cat "$backup/original.sha256")" = "$stock" ] || die "backup manifest mismatch"
    [ "$(hash "$backup/nestlocal")" = "$stock" ] || die "backup checksum mismatch"
    [ "$(cat "$backup/nlclient.sha256")" = "$native" ] || die "native executable changed; review manually"
    [ "$(cat "$backup/test.sha256")" = "$original" ] || die "not the installed test build"
    cp -p "$backup/nestlocal" "$stage/new"
    expected=$stock
    ;;
*) die "unknown operation";;
esac
[ "$(hash "$stage/new")" = "$expected" ] || die "candidate checksum mismatch"
stopping=1
monit stop nestlocal
n=0
while pidof nestlocal >/dev/null 2>&1; do
    n=$((n+1)); [ "$n" -lt 30 ] || die "daemon did not stop"
    sleep 1
done
mv -f "$stage/new" "$target"
swapped=1
sync
monit start nestlocal
healthy "$expected" || die "daemon failed health check"
[ "$(hash /nestlabs/sbin/nlclient)" = "$native" ] || die "unexpected native binary change"
stopping=0
echo "SUCCESS: $operation; daemon SHA256 $expected"
echo "Backup retained at $backup; no reboot required."
monit summary
