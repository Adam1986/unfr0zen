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
transaction and rollback with journal preservation, explicit system-specific
temperature limits and reboot; validate cold boot, worker readiness, normal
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
