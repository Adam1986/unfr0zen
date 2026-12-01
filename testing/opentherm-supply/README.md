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

Offline usage (Linux, from the kit directory):

```sh
sha256sum -c SHA256SUMS
./nlclient-patch-tool --prepare-supply /path/to/nlclient /path/to/nlclient.undo.gz normal/custom-screen.o managed/managed-custom-screen.o candidate
```

Input copies must come from the same thermostat. Keep them private.
The output directory must not already exist. The generated executable and
matching journal are for local analysis only. Do not install them manually.

Remaining release gates: port the managed Rust producer/readback to the
v0.6.1 bridge without reverting schema or radio changes; test the patch tool
against an actual 6.4-8 installation; implement durable two-executable
transaction and rollback with journal preservation, explicit system-specific
temperature limits and reboot; validate cold boot, worker readiness, normal
heating, sleep/wake, commanded temperature and rollback. Publish only after
these gates pass. Native setter return is not a separate Heat Link ACK.
