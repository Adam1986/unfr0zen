# Maximum supply temperature — experimental public testing

**Independent test build for third-generation Nest Learning Thermostats running official Unfr0zen v0.6.1. Windows PowerShell or Linux installation.** This is not official Unfr0zen, a USB installer or an OTA update. It modifies the native `nlclient` executable as well as the local daemon. Keep a verified NAND backup of this thermostat and a way to operate heating independently. Do not use this on a thermostat you cannot physically access.

## What is included

The standard OpenTherm and equipment-aware True Radiant/Early-On features, plus:
- Pro Setup maximum supply temperature readback and guarded MQTT, Zigbee2MQTT and Matter controls.
- Readiness and command status diagnostics. The control uses the existing Nest native setter and the original Pro Setup 1–100°C setting range (not a recommended boiler operating range). It never changes the setting during installation.
- Guarded writes require valid OpenTherm state, a valid readback, the native worker and a matching transaction acknowledgement. No optimistic readback or automatic retries of dispatched writes. A native setter acknowledgement is not a separate Heat Link or boiler acknowledgement.

All three transports use the same guarded native command producer. MQTT and Zigbee2MQTT offer a numeric setting; Matter uses a standard Mode Select endpoint with whole-degree choices and a separate readback sensor. The optional Matter diagnostics companion exposes readiness and command status. No MQTT broker is required for Zigbee or Matter. New radio controls require physical testing; cross-transport regression tests do not establish hardware validation.

## Compatibility

| Requirement | Initial supported configuration |
| --- | --- |
| Hardware | Gen 3 (Diamond3), ARMv7 |
| Nest firmware | 6.4-8, exact reviewed native variant |
| Unfr0zen | Official v0.6.1 or standard OpenTherm public testing r5 |
| Native configuration | Reviewed installed image with no optional menu sections and cloud blocking enabled |
| Install host | Windows PowerShell 5.1/7 with OpenSSH and tar, or Linux with Python 3 and OpenSSH |
| Write integration | MQTT (previous pilot tested), Zigbee2MQTT and Matter (experimental) |

The native binary checksum is checked, not just the firmware version. Other native configurations (including optional menu sections) may have different hashes even on 6.4-8 and will be refused. Do not bypass the checks. Direct upgrade and rollback from the standard r5 daemon are implemented and tested in host regressions but not yet independently verified on hardware.

## Install

**Deployment and rollback testing:** Both Windows and Linux scripts are provided, but end-to-end installation and rollback on a physical thermostat have only been tested using Windows PowerShell. Linux deployment and rollback have not yet been validated on hardware; feedback from Linux testers is welcome.

1. If needed, install [official Unfr0zen v0.6.1](https://github.com/unfr0zen/unfr0zen/releases/tag/v0.6.1) following the [official guide](https://unfr0zen.com/install/). Make and verify a NAND backup of this exact unit using the [official backup procedure](https://unfr0zen.com/integrations/#backup).
2. Keep working Wi-Fi and SSH available, and confirm physical control of the thermostat. Disable any supply-temperature automations.
3. Extract the complete maximum supply testing ZIP into a new directory. Verify its published SHA-256 if supplied. The complete release ZIP contains both open-source ARM objects (`normal/custom-screen.o` and `managed/managed-custom-screen.o`), `native-profile.json` and the local generation scripts. Do not mix files from different packages.
4. Open a terminal in the extracted directory. Windows PowerShell:

```powershell
.\deploy.ps1
```

Linux:

```sh
sh deploy.sh
```

Confirm BACKUP, enter the Nest IP address, wake the display when prompted and authenticate. The script retrieves the current native image and official undo journal over read-only SSH, prepares the patch on your PC, verifies both directions, then asks for DEPLOY. Wake/authenticate again for the transfer. No custom Windows executable is needed. Two SSH connections are normal.

For read-only verification on Windows, run `./prepare.ps1` instead. It retrieves and verifies the native files locally but performs no installation, service changes or reboot. It can also reuse existing private copies with `-InstalledNative` and `-OriginalJournal`; both are required together. Temporary candidate files are removed after verification.

The installer automatically recognises a supported official or r5 installation. It preserves the official backup and records the prior daemon, replaces the verified native/daemon/journal together, enables control and schedules one normal reboot. A successful installation message confirms the files on disk, not completed boot. Check the physical thermostat and heating, then the selected integration's reconnection and Home Assistant. The maximum supply control becomes available once native readiness is established. No separate enablement script is required.

## Test safely

Start from the existing Pro Setup value, test a small change within your usual boiler operating range while physically present, confirm the Nest's Pro Setup readback, and restore the original value. The full setting range is not a recommendation to use extreme values. Leave automations disabled until behavior has been verified. The maximum setting is a limit used by the Nest, not a guarantee of instantaneous boiler flow temperature.

## Rollback

Use the rollback script **from this maximum supply package**:

```powershell
.\rollback.ps1
```

On Linux, run `sh rollback.sh` instead.

It restores the previous daemon (official v0.6.1 or public r5), the original native executable and its undo journal, removes the control opt-in and requests a normal reboot. After boot verify physical operation and integration connectivity. It does not undo a temperature setting you deliberately changed; restore that in Pro Setup if necessary.

Do not run the standard daemon-only rollback or an upstream update while the native experiment is installed. After rolling back to r5 with this package, the standard public release rollback can return to official v0.6.1. Automatic updates remain disabled in the test daemon. An interrupted operation may retain a recovery lock and backup: do not delete them blindly. Multi-file replacement is not atomic against power loss; NAND recovery remains essential.

## Native patch and privacy

The release includes only open-source ARM relocatable objects, scripts and the reviewed ABI address/layout profile. The installer recovers the exact stock image from the user's own installed native executable and official undo journal, links the normal object to reproduce the installed image, then links the managed object and derives the ELF/menu changes locally. It generates a new UFP1 undo journal locally and verifies its exact expanded SHA-256, candidate SHA-256 and both forward and reverse operations. Gzip encoding may vary; expanded content and native images must match the reviewed hashes. No precomputed recipe, proprietary executable or original undo bytes are distributed; no custom Windows executable or Python installation is needed on Windows. Local copies of firmware and undo journals are private; never post them or NAND images publicly.

## Validation and feedback

Physical pilot on 6.4-8 (Windows PowerShell only): script-only patching using the original private journal, single-stage deployment, normal reboot, MQTT control and rollback to official v0.6.1 were exercised successfully. The local object-generation packaging is a subsequent change and requires its own physical installation and rollback validation. The managed native candidate and expanded undo journal are constrained to the same reviewed checksums. Direct upgrade from r5 and rollback to r5 have host-test coverage but have not been tested on the thermostat. No claim of broader compatibility, safety certification or production readiness.

Report issues at [GitHub Issues](https://github.com/Adam1986/unfr0zen/issues), including firmware, Unfr0zen version, integration, installer output and native SHA-256 if requested. Remove serial numbers, IP addresses, passwords and tokens before sharing. Do not post proprietary executable files. For native hash mismatches, report the hash and firmware first; further compatibility work needs separate review.

Based on [Unfr0zen v0.6.1](https://github.com/unfr0zen/unfr0zen/releases/tag/v0.6.1). Fork source under GNU GPL v3; third-party firmware rights are separate. Experimental, no warranty.

## Radio integration setup

For Zigbee2MQTT install the bundled updated external converter, restart Zigbee2MQTT and re-interview the device if the new endpoint is not yet present. For Matter, allow the existing controller to refresh the node's endpoints; the maximum setting appears as a select, not a numeric slider. Update the optional Home Assistant Matter diagnostics companion for write readiness/status. Do not remove existing pairings simply to upgrade. Radio commands acknowledge submission, not physical completion; check confirmed readback. Neither transport has yet been tested on hardware for maximum supply control.
