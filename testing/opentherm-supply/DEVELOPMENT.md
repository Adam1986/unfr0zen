# Developer notes — private native preparation history

**Historical private pilot instructions. Public candidate packaging uses the forward recipe and the current README. Do not distribute private undo journals.**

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
Official v0.6.1 and the exact public OpenTherm r5 daemon are supported directly, provided its original official backup is intact. Disable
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
and reboots after verification. Rollback.ps1 restores all three previous files (official or public r5)
and removes the opt-in, then reboots. It does NOT restore a maximum supply
setting that was deliberately changed during testing. Review and restore the
setting via physical Pro Setup if necessary. Do not run the standard daemon-only
rollback script while this native experiment is installed. A failed/interrupted
operation may leave a recovery lock and backup: do not delete it blindly.
Power-loss atomicity across multiple files is not guaranteed; keep NAND recovery
available. Do not publish publicly until end-to-end physical testing passes.

The installer verifies all three installed files, creates the 1–100°C opt-in and requests one normal reboot. Runtime readiness guards prevent native writes without valid state and a fresh worker heartbeat. No temperature command is sent. After boot, confirm physical operation; `verify.ps1` is optional. `enable.ps1` is only for earlier read-only pilots. Rollback restores the prior daemon, original native and journal, removes the opt-in and reboots. The standard public testing backup is left untouched; after rolling back to r5, its own rollback remains available. Unknown daemon versions and native profiles are refused.

The full pilot ZIP must include `nlclient-6.4-8.patch.gz`, `native-journal.ps1`
and `apply-patch.ps1` beside deploy.ps1. The GitHub CI base artifact includes the
scripts but cannot include the reviewed journal until it has been added to the
repository; the separately assembled pilot ZIP includes that journal. Do not use
an unbundled artifact as a complete installer. No custom Windows exe is required.

On the verified official baseline, a valid old root-only opt-in marker from previous experiments is archived in the verified pilot backup after services stop. Unknown marker formats, symlinks and unresolved commands still cause refusal. The archived marker is not re-enabled by rollback. Installation never changes the configured maximum supply temperature.

Failed swaps capture local startup diagnostics before recovery. If a recovery reboot is requested, its lock is retained until the official files and running processes have been independently verified. Do not delete an active lock or clear the native screen guard. Supply writes remain subject to runtime readiness.

## Assemble a public candidate (maintainer only)

Wait for the CI build and script tests to pass. Download the ARMv7 artifact for the reviewed source commit. Keep the original managed journal private. Run:

```sh
python3 testing/opentherm-supply/package-public.py CI_ARTIFACT.zip PRIVATE_JOURNAL.gz unfr0zen-opentherm-supply-v0.6.1-windows.zip --source-commit REVIEWED_COMMIT --daemon-sha256 REVIEWED_SHA256
```

This verifies the source commit and explicitly reviewed daemon checksum, creates the forward-only recipe locally, whitelists user-facing files and writes the ZIP and checksum. It does not upload anything. The original journal, native executable and developer-only scripts are excluded. Do not publish until the forward-only reconstruction has been validated on a real installation and the replacement payload's redistribution terms have been reviewed. The public recipe contains replacement bytes derived from the open-source native builder, relocated addresses and menu edits; removal of original undo bytes is not by itself legal clearance.

## Local generation migration (development)

`local_native.py` and `native-profile.json` implement the restricted 6.4-8
builder without a precomputed recipe. CI links the two open-source objects
and requires their reviewed object and payload SHA-256 values. The profile
contains only native addresses, ABI/layout constants and checksums; original
bytes, payload bytes and journals are not included. The menu and ELF header
edits are generated from the local stock image. The exact installed image,
managed candidate and expanded UFP1 journal hashes remain release gates.
The installers now use the local generators. The private recipe-based
instructions above are historical, not the current release process. Optional private offline test (do not upload stock):

```sh
python3 testing/opentherm-supply/test-local-native.py NORMAL_OBJECT MANAGED_OBJECT PRIVATE_STOCK
```

## Current secret-free packaging

CI builds the daemon and the normal/managed relocatable ARM objects using the reviewed clang-19 toolchain, checks their object and linked payload hashes, and assembles a complete whitelisted ZIP using `package-public.py`. The Windows and Linux installers generate the candidate and journal locally. No stock image, precomputed recipe, journal or custom Windows executable is an input to packaging. On a supply release tag, GitHub creates a separate draft pre-release only after the build and Windows tests pass. The draft must not be published before physical validation; standard OpenTherm releases remain separate.
