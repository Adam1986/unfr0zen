#!/bin/sh
set -eu
dir=$(CDPATH= cd -- "$(dirname "$0")" && pwd)
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
cp "$dir/deploy.sh" "$dir/rollback.sh" "$dir/remote-deploy.sh" "$tmp/"
mkdir "$tmp/bin"
cat > "$tmp/bin/ssh" <<'EOF'
#!/bin/sh
case "$*" in *root@192.168.0.123*operation=rollback*) ;; *) exit 42;; esac
[ -z "$(cat)" ] || exit 43
echo MOCK_ROLLBACK_OK
EOF
chmod +x "$tmp/bin/ssh"
out=$(printf '999.1.2.3\n192.168.0.123\nROLLBACK\n\n' | PATH="$tmp/bin:$PATH" sh "$tmp/rollback.sh")
printf '%s\n' "$out" | grep -q 'Enter a valid IPv4 address'
printf '%s\n' "$out" | grep -q 'MOCK_ROLLBACK_OK'
if printf '192.168.0.123\nDEPLOY\n\n' | PATH="$tmp/bin:$PATH" sh "$tmp/rollback.sh"; then
    echo 'Rollback accepted incorrect confirmation' >&2
    exit 1
fi
echo 'Rollback entry point tests passed'
