#!/usr/bin/env python3
"""Optional password pre-entry for the public test deployment."""
import getpass
import hashlib
import ipaddress
import re
import sys
import threading
import warnings
from pathlib import Path


def drain(receive, output):
    while True:
        chunk = receive(32768)
        if not chunk:
            return
        output.write(chunk)
        output.flush()


def verified_client(host):
    import paramiko

    client = paramiko.SSHClient()
    known_hosts = Path.home() / ".ssh" / "known_hosts"
    if not known_hosts.is_file():
        raise RuntimeError("Verify the Nest host key with ordinary SSH first")
    client.load_host_keys(str(known_hosts))
    if client.get_host_keys().lookup(host) is None:
        raise RuntimeError("Nest host key is not known; verify it with ordinary SSH first")
    client.set_missing_host_key_policy(paramiko.RejectPolicy())
    return client


def main():
    if len(sys.argv) == 3 and sys.argv[1] == "--available":
        try:
            ipaddress.IPv4Address(sys.argv[2])
            verified_client(sys.argv[2]).close()
            return 0
        except Exception:
            return 1
    if len(sys.argv) != 4:
        raise ValueError("usage: deploy-password.py NEST_IP install|rollback SHA256")
    host, operation, expected = sys.argv[1:]
    ipaddress.IPv4Address(host)
    if operation not in ("install", "rollback") or not re.fullmatch(r"[a-f0-9]{64}", expected):
        raise ValueError("invalid deployment operation or checksum")
    try:
        import paramiko
    except ImportError:
        raise RuntimeError("Paramiko is required: install it in your local Python environment") from None

    directory = Path(__file__).resolve().parent
    remote = (
        f"operation={operation}; expected={expected}\n"
        + (directory / "remote-deploy.sh").read_text(encoding="utf-8")
    )
    if operation == "install":
        digest = hashlib.sha256()
        with (directory / "nestlocal-armv7").open("rb") as payload:
            for chunk in iter(lambda: payload.read(65536), b""):
                digest.update(chunk)
        if digest.hexdigest() != expected:
            raise ValueError("local binary checksum mismatch")
    client = verified_client(host)

    if operation == "install":
        print("Before installing, you must have a NAND backup of this thermostat from the official Unfr0zen installer, stored safely on your computer.")
        print("If you do not have one, cancel and use the official installer Backups page first: https://unfr0zen.com/integrations/#backup")
        if input("Type BACKUP to confirm you have a usable NAND backup: ") != "BACKUP":
            print("Installation cancelled. No changes made to the thermostat.")
            return 1
    confirm = "ROLLBACK" if operation == "rollback" else "DEPLOY"
    if input(f"Type {confirm} to {operation} on {host}: ") != confirm:
        return 1
    # Refuse getpass's insecure fallback when no real terminal is available.
    with warnings.catch_warnings():
        warnings.simplefilter("error", getpass.GetPassWarning)
        password = getpass.getpass("Nest root SSH password (Enter for SSH keys): ")
    try:
        print("A successful operation will reboot the thermostat automatically.")
        print("Wake the Nest by pressing its ring (do not change the setpoint).")
        input("Press Enter when it is awake; deployment will connect immediately: ")
        try:
            client.connect(
                host, username="root", password=password or None,
                allow_agent=not password, look_for_keys=not password,
                timeout=15, banner_timeout=15, auth_timeout=15,
            )
        finally:
            del password
        channel = client.get_transport().open_session(timeout=15)
        channel.exec_command(remote)
        # Drain both output streams while sending the raw binary. No PTY,
        # password or base64 data is mixed with the deployment stream.
        readers = [
            threading.Thread(target=drain, args=(channel.recv, sys.stdout.buffer), daemon=True),
            threading.Thread(target=drain, args=(channel.recv_stderr, sys.stderr.buffer), daemon=True),
        ]
        for reader in readers:
            reader.start()
        if operation == "install":
            with (directory / "nestlocal-armv7").open("rb") as payload:
                while True:
                    chunk = payload.read(65536)
                    if not chunk:
                        break
                    channel.sendall(chunk)
        channel.shutdown_write()
        status = channel.recv_exit_status()
        for reader in readers:
            reader.join()
        if status != 0:
            print("Deployment did not complete successfully; check Monit/sleep before retrying.", file=sys.stderr)
        return status if status >= 0 else 1
    finally:
        client.close()


if __name__ == "__main__":
    try:
        sys.exit(main())
    except (Exception, KeyboardInterrupt) as error:
        # Avoid printing library exception details that might contain sensitive data.
        if isinstance(error, (ValueError, RuntimeError, getpass.GetPassWarning)):
            print(f"Deployment failed: {error}", file=sys.stderr)
        else:
            print(f"Deployment failed ({type(error).__name__})", file=sys.stderr)
        print("If connected, wake the Nest, reconnect and check Monit/sleep before retrying.", file=sys.stderr)
        sys.exit(1)
