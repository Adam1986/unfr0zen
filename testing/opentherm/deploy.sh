#!/bin/sh
set -eu
cd "$(dirname "$0")"
operation=install
[ "$#" -ge 1 ] && [ "$#" -le 2 ] || { echo "Usage: sh deploy.sh NEST_IP [rollback]"; exit 1; }
host=$1
[ "$#" -eq 1 ] || operation=$2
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
echo "SSH to the Nest first and run: monit stop nlsleepd"
printf 'Type DEPLOY to %s on %s: ' "$operation" "$host"
read answer
[ "$answer" = DEPLOY ] || exit 1
remote="operation=$operation; expected=$expected
$(cat remote-deploy.sh)"
ssh -T "root@$host" "$remote" < "$payload"
