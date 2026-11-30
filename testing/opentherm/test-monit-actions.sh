#!/bin/sh
set -eu
dir=$(CDPATH= cd -- "$(dirname "$0")" && pwd)
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
sed '/^trap cleanup 0/,$d' "$dir/remote-deploy.sh" > "$tmp/helpers.sh"
. "$tmp/helpers.sh"
sleep() { :; }
monit() {
    if [ "$1" = summary ]; then
        printf "Process 'nestlocal' %s\n" "$(cat "$tmp/state")"
        return 0
    fi
    calls=$(cat "$tmp/calls")
    printf '%s\n' "$((calls+1))" > "$tmp/calls"
    if [ "$mode" = fatal ]; then
        echo 'monit: service does not exist' >&2
        return 1
    fi
    if [ "$mode" = busy ] || [ "$calls" -lt 3 ]; then
        echo 'monit: action failed -- Other action already in progress -- please try again later' >&2
        return 1
    fi
    case "$1" in
        stop) echo 'Not monitored' > "$tmp/state";;
        start) echo 'Running' > "$tmp/state";;
        *) return 2;;
    esac
}
pidof() { [ "$(cat "$tmp/state")" = Running ]; }
mode=normal
echo 0 > "$tmp/calls"
echo Running > "$tmp/state"
stop_service nestlocal
[ "$(cat "$tmp/calls")" = 4 ]
[ "$(cat "$tmp/state")" = 'Not monitored' ]
echo 0 > "$tmp/calls"
monit_action start nestlocal
[ "$(cat "$tmp/calls")" = 4 ]
[ "$(cat "$tmp/state")" = Running ]
mode=fatal
echo 0 > "$tmp/calls"
if monit_action stop nestlocal; then exit 1; fi
[ "$(cat "$tmp/calls")" = 1 ]
mode=busy
echo 0 > "$tmp/calls"
if monit_action stop nestlocal; then exit 1; fi
[ "$(cat "$tmp/calls")" = 60 ]
[ "$(cat "$tmp/state")" = Running ]
echo 'Monit busy retry and bounded failure tests passed'
