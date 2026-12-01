# Unfr0zen – OpenTherm & True Radiant public testing

> [!CAUTION]
> **Experimental testing fork — not an official Unfr0zen release or a standalone installer.**
>
> This fork is based on official Unfr0zen **v0.6.1** and provides a manually installed test daemon for existing third-generation Nest Learning Thermostats (Diamond3). Do not use the standard Unfr0zen USB installer from this fork, flash this package, or install it via OTA. Initial Windows deployment and rollback have been tested on a Gen 3 Nest running firmware 6.4-8; broader hardware and integration validation remains outstanding. Have an alternative way to heat your home.

## Installation

**Read the [manual installation and rollback guide](testing/opentherm/README.md) before downloading or installing anything.**

- Already running official Unfr0zen v0.6.1 on a Gen 3 Nest? Have a working Wi-Fi connection, SSH access and a **NAND backup of that thermostat** made with the official installer. Follow the manual guide. The deployment script requires backup confirmation before connecting.
- Zigbee and Matter do not require MQTT. Wi-Fi and SSH are needed for this test package even when the chosen integration uses another radio. A Nest with failed Wi-Fi cannot use these SSH scripts. Keep Wi-Fi and SSH available for rollback.
- Not yet running official Unfr0zen v0.6.1? Use the [official upstream release](https://github.com/unfr0zen/unfr0zen/releases/tag/v0.6.1) and [official installation guide](https://unfr0zen.com/install/) first.
- [Download the experimental testing pre-release package](https://github.com/Adam1986/unfr0zen/releases).

Install with `.\deploy.ps1` (Windows) or `sh deploy.sh` (Linux). Revert with `.\rollback.ps1` or `sh rollback.sh`. Both prompt for the Nest IP address and schedule a normal reboot after verification. Confirm normal thermostat and integration operation after boot. The test daemon disables automatic updates; rollback restores the official daemon and its normal update capability if supported.

**Deployment and rollback testing:** Both Windows and Linux scripts are provided, but end-to-end installation and rollback on a physical thermostat have only been tested using Windows PowerShell. Linux deployment and rollback have not yet been validated on hardware; feedback from Linux testers is welcome.

The ZIP includes the ARMv7 nestlocal daemon, SHA-256 checksum, source commit, Windows and Linux SSH deployment and rollback scripts, instructions, Zigbee2MQTT converter and experimental Home Assistant Matter companion. It contains no USB installer or OTA firmware bundle. The scripts replace only the daemon and verify the original backup; they do not apply native firmware patches.

## What is being tested?

| Feature | MQTT | Zigbee2MQTT | Matter |
| --- | --- | --- | --- |
| Equipment-aware Early-On / True Radiant | Yes | Yes | Yes |
| True Radiant maximum duration | Slider | Slider | Mode Select |
| OpenTherm temperatures and supported DHW control | Yes | Yes | Yes |
| Extended boiler diagnostics | Yes | Yes | Experimental HA companion |

These are implemented features, not a claim of physical validation. OpenTherm monitoring does not require MQTT when using Zigbee or Matter. Measurements depend on boiler and firmware capabilities. OpenTherm decoding uses the native event declarations by field name rather than assuming a fixed field order; unknown native builds without a declaration remain unavailable. Experimental maximum supply temperature control is deliberately excluded.

Read the [OpenTherm telemetry guide](testing/opentherm/README.md#how-opentherm-data-works) for how data is collected, what entities to expect, refresh timing, and practical monitoring examples.

## Compatibility and feedback

Previous feature testing used Nest firmware 6.4-8. Other Gen 3 firmware versions are welcome for compatibility testing; follow the [firmware reporting instructions](testing/opentherm/README.md#nest-firmware-compatibility-versions-other-than-64-8). The v0.6.1 candidate has undergone initial Windows deployment and rollback testing; independent real-world testing of all three transports, other firmware and Linux deployment/rollback remains outstanding.

Report test results and problems in [this fork's GitHub Issues](https://github.com/Adam1986/unfr0zen/issues). Do not report fork-specific issues to upstream.

## Upstream and licensing

This is an independent testing fork of [Unfr0zen](https://github.com/unfr0zen/unfr0zen), based on [v0.6.1](https://github.com/unfr0zen/unfr0zen/releases/tag/v0.6.1). See the [original upstream README](https://github.com/unfr0zen/unfr0zen/blob/v0.6.1/README.md) for general project information, credits and official installation documentation.

Licensed under [GNU GPL v3.0](LICENSE). No warranty; experimental use is at your own risk.
