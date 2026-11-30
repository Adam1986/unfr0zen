#!/bin/sh
set -eu
cd "$(dirname "$0")"
operation=install
[ "$#" -le 2 ] || { echo "Usage: sh deploy.sh [NEST_IP] [rollback]"; exit 1; }
host=${1:-}
if [ "$#" -eq 1 ] && [ "$host" = rollback ]; then
    operation=rollback
    host=
elif [ "$#" -eq 2 ]; then
    operation=$2
fi
case "$operation" in install|rollback) ;; *) echo "Invalid operation"; exit 1;; esac
valid_ip() {
    printf '%s\n' "$1" | awk -F. '
        NR != 1 || NF != 4 { exit 1 }
        { for (i=1; i<=4; i++)
            if ($i !~ /^(0|[1-9][0-9]?[0-9]?)$/ || $i+0 > 255) exit 1 }
    '
}
if [ -z "$host" ]; then
    while :; do
        printf 'Nest IP address: '
        IFS= read -r host || exit 1
        if valid_ip "$host"; then break; fi
        echo 'Enter a valid IPv4 address, for example 192.168.0.123.'
    done
elif ! valid_ip "$host"; then
    echo 'Invalid IPv4 address'
    exit 1
fi
if [ "$operation" = install ]; then
    expected=$(awk 'NR==1 {print $1}' nestlocal-armv7.sha256)
    case "$expected" in ''|*[!0-9a-f]*) exit 1;; esac
    [ "$(printf %s "$expected" | wc -c)" -eq 64 ] || exit 1
    sha256sum -c nestlocal-armv7.sha256
    payload=nestlocal-armv7
else
    expected=0000000000000000000000000000000000000000000000000000000000000000
    payload=/dev/null
fi
# Automatically use pre-entry when the bundled helper is ready.
if command -v python3 >/dev/null 2>&1 && [ -f deploy-password.py ] &&
    python3 deploy-password.py --available "$host" >/dev/null 2>&1; then
    exec python3 deploy-password.py "$host" "$operation" "$expected"
fi
if [ "$operation" = install ]; then
    echo 'Before installing, you must have a NAND backup of this thermostat from the official Unfr0zen installer, stored safely on your computer.'
    echo 'If you do not have one, cancel and use the official installer Backups page first: https://unfr0zen.com/integrations/#backup'
    printf 'Type BACKUP to confirm you have a usable NAND backup: '
    IFS= read -r answer || exit 1
    if [ "$answer" != BACKUP ]; then
        echo 'Installation cancelled. No changes made to the thermostat.'
        exit 1
    fi
fi
echo 'Using standard SSH authentication; enter the password when prompted.'
command -v ssh >/dev/null || { echo 'OpenSSH client required' >&2; exit 1; }
remote="operation=$operation; expected=$expected
$(cat remote-deploy.sh)"
confirm=DEPLOY
[ "$operation" != rollback ] || confirm=ROLLBACK
printf 'Type %s to %s on %s: ' "$confirm" "$operation" "$host"
read -r answer
[ "$answer" = "$confirm" ] || exit 1
echo 'A successful operation will reboot the thermostat automatically.'
echo 'Wake the Nest by pressing its ring (do not change the setpoint).'
printf 'Press Enter when it is awake; enter the SSH password promptly if requested: '
read -r answer
if ssh -T -o ConnectTimeout=15 -o ConnectionAttempts=3 "root@$host" "$remote" < "$payload"; then
    exit 0
else
    rc=$?
    echo 'SSH deployment failed; wake the Nest, reconnect and check Monit/sleep. Do not retry until the previous deployment has finished.' >&2
    exit "$rc"
fi
