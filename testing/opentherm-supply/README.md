# Maximum supply temperature — native preparation (v0.6.1)

**Developer-only preparation kit. Not a deployment package. No thermostat writes.**

The standard OpenTherm public test stays on main. This branch uses the existing
native main-thread event queue and guarded managed setter previously tested on
6.4-8. Initial support is restricted to the reviewed stock and installed native
SHA-256 values. Other firmware or native variants must be reviewed separately.

The patch tool uses a local copy of the installed executable and its official
undo journal to recover the exact stock ELF, then checks that the normal v0.6.1
screen object reproduces the current image byte-for-byte (including optional
menu entries and internet-check URL). It links the managed screen object with
the same options, validates native ABI landmarks, and verifies both forward
and reverse journal operations. If the original image cannot be reproduced,
it refuses to build a candidate. No proprietary executable is distributed.

Windows (from the extracted Windows CI artifact, PowerShell):

```powershell
.\prepare.ps1
```

This prompts for the Nest IP address and streams the existing native executable
and undo journal over one read-only SSH session. Keep the thermostat awake
during the transfer. The script checks the package and creates a private
local directory for the originals and candidate; no service is stopped and
nothing is written on the thermostat. It prints the two input hashes and
candidate manifest. If the tool refuses the image, do not attempt deployment.

Offline usage (Linux, from the kit directory):

```sh
sha256sum -c SHA256SUMS
./nlclient-patch-tool --prepare-supply /path/to/nlclient /path/to/nlclient.undo.gz normal/custom-screen.o managed/managed-custom-screen.o candidate
```

Input copies must come from the same thermostat. Keep them private.
The output directory must not already exist. The generated executable and
matching journal are for local analysis only. Do not install them manually.

The managed Rust producer and readback have been ported to the v0.6.1 bridge
for MQTT, retaining schema-aware telemetry and the other integrations.
Writes remain opt-in and require a fresh managed worker and matched native ACK.
Remaining release gates: pass host regressions; test the patch tool
against an actual 6.4-8 installation; implement durable two-executable
transaction and rollback with journal preservation, the native setting range and reboot; validate cold boot, worker readiness, normal
heating, sleep/wake, commanded temperature and rollback. Publish only after
these gates pass. Native setter return is not a separate Heat Link ACK.

## Script-only native patch application

The first real-device offline preparation succeeded on the reviewed 6.4-8
native image, with no optional menu sections and cloud blocking enabled.
The generated journal is not yet bundled. The PowerShell reader applies the
existing official journal in reverse and the managed journal forward, with
strict SHA-256 checks, edit bounds, original-byte checks, and reverse
verification. It does not need a custom Windows executable. The current
helper is pinned to the observed candidate and journal hashes. It only
produces local files, and is not a live deployment script. The developer
patch builder remains available for generating and reviewing future variants.

Do not upload complete native binaries or backup images. The generated
managed journal contains byte edits and the added native payload, rather
than a complete executable; review it before packaging.

## Physical pilot (Windows only, not a public release)

After the script-only verification, use the separately built ARMv7 pilot artifact.
First roll back the standard public testing daemon to official v0.6.1. Disable
supply-temperature automations and ensure the thermostat and normal heating
are locally accessible. The installer uses the native Pro Setup setting range
of 1–100°C without prompting; this is not a recommended boiler operating range.
Run deploy.ps1 and follow the prompts. The installer retrieves the installed native
image and official journal over read-only SSH, checks both, locally applies the
bundled managed patch, and verifies the output and reverse patch automatically.
No prior preparation or candidate directory is required. It accepts the exact
reviewed installed native image; the original journal must reconstruct the exact
stock image and roundtrip to the installed binary. Two SSH connections are used:
read-only preparation, then deployment after explicit confirmation. It does
not distribute a native executable. The daemon and locally generated candidate
are transferred together. It backs up the official daemon, native executable and
journal on scratch before replacing files, uses verified same-filesystem renames,
and reboots after verification. Rollback.ps1 restores all three original files
and removes the opt-in, then reboots. It does NOT restore a maximum supply
setting that was deliberately changed during testing. Review and restore the
setting via physical Pro Setup if necessary. Do not run the standard daemon-only
rollback script while this native experiment is installed. A failed/interrupted
operation may leave a recovery lock and backup: do not delete it blindly.
Power-loss atomicity across multiple files is not guaranteed; keep NAND recovery
available. Do not publish publicly until end-to-end physical testing passes.

The initial pilot verifies all three installed files, re-enables Monit monitoring, and requests a normal reboot. It deliberately does not create the write opt-in. After boot, confirm the physical thermostat works and run `verify.ps1` for read-only checks of the running executables, sleep service and fresh mode-4 worker heartbeat. After successful verification, with the thermostat physically accessible and supply-temperature automations disabled, run `enable.ps1`. This rechecks the installed and running images, original backup, heartbeat, screen guard, OpenTherm settings and unresolved-command state before atomically creating the 1–100°C opt-in and scheduling a normal reboot. No binaries are replaced or temperature commands sent. `verify.ps1` supports both read-only and enabled states. Rollback verifies restored files on disk and requests a normal reboot, rather than claiming process health while sleep is stopped. The original and managed native checksums both refer to the same reviewed diagnostic schema.

The full pilot ZIP must include `nlclient-6.4-8.patch.gz`, `native-journal.ps1`
and `apply-patch.ps1` beside deploy.ps1. The GitHub CI base artifact includes the
scripts but cannot include the reviewed journal until it has been added to the
repository; the separately assembled pilot ZIP includes that journal. Do not use
an unbundled artifact as a complete installer. No custom Windows exe is required.

On the verified official baseline, a valid old root-only opt-in marker from previous experiments is archived in the verified pilot backup after services stop. Unknown marker formats, symlinks and unresolved commands still cause refusal. The archived marker is not re-enabled by rollback. Installation never changes the configured maximum supply temperature.

Failed swaps capture local startup diagnostics before recovery. If a recovery reboot is requested, its lock is retained until the official files and running processes have been independently verified. Do not delete an active lock or clear the native screen guard. Only enable writes through the guarded enablement step after normal boot verification.
