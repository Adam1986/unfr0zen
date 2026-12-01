# Unfr0zen — OpenTherm maximum supply temperature testing

> [!CAUTION]
> Experimental native patch for **third-generation Nest, official Unfr0zen v0.6.1, reviewed 6.4-8 native image**. Not an official release, USB installer or OTA update. Keep a verified NAND backup and independent heating access.

This branch extends the standard [OpenTherm & True Radiant public test](https://github.com/Adam1986/unfr0zen/tree/main) with Pro Setup maximum supply temperature readback and guarded MQTT control in Home Assistant. The standard release on main is unchanged.

**Read the [installation, compatibility and rollback guide](testing/opentherm-supply/README.md) first.** The complete Windows package is being prepared; a bare CI build artifact is not an installable release.

```powershell
.\deploy.ps1
```

To revert, use the rollback script from the **same maximum supply package**:

```powershell
.\rollback.ps1
```

The installer patches a local copy of the user's own native binary and reconstructs the original undo bytes locally. It accepts the exact reviewed native image only. It preserves the standard release backup, enables guarded control at first normal reboot and does not change the configured maximum. No separate enablement step or range prompts. MQTT is required for supply writes; Zigbee and Matter retain standard OpenTherm telemetry features.

See [GitHub Issues](https://github.com/Adam1986/unfr0zen/issues) for feedback. For general project documentation and credits, see [upstream Unfr0zen](https://github.com/unfr0zen/unfr0zen). GPL v3 for the fork; third-party firmware rights are separate.
