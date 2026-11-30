#!/bin/sh
set -eu
cd "$(dirname "$0")"
operation=install
[ "$#" -ge 1 ] && [ "$#" -le 3 ] || { echo "Usage: sh deploy.sh NEST_IP [rollback] [--pre-enter-password]"; exit 1; }
host=$1
shift
preenter=0
for arg in "$@"; do
    case "$arg" in
        rollback) operation=rollback;;
        --pre-enter-password) preenter=1;;
        *) echo "Unknown option: $arg" >&2; exit 1;;
    esac
done
case "$host" in ''|*[!0-9.]*) echo "IPv4 address required"; exit 1;; esac
case "$operation" in install|rollback) ;; *) exit 1;; esac
expected=$(awk 'NR==1 {print $1}' nestlocal-armv7.sha256)
case "$expected" in ''|*[!0-9a-f]*) exit 1;; esac
[ "$(printf %s "$expected" | wc -c)" -eq 64 ] || exit 1
if [ "$operation" = install ]; then
    sha256sum -c nestlocal-armv7.sha256
    payload=nestlocal-armv7
else
    payload=/dev/null
fi
if [ "$preenter" = 1 ]; then
    command -v python3 >/dev/null || { echo 'Python 3 and Paramiko required for password pre-entry' >&2; exit 1; }
    exec python3 deploy-password.py "$host" "$operation" "$expected"
fi
command -v ssh >/dev/null || { echo 'OpenSSH client required' >&2; exit 1; }
remote="operation=$operation; expected=$expected
$(cat remote-deploy.sh)"
printf 'Type DEPLOY to %s on %s: ' "$operation" "$host"
read -r answer
[ "$answer" = DEPLOY ] || exit 1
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
