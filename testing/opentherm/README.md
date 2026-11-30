# OpenTherm and True Radiant public testing (Gen 3)
**Experimental, not an official release.** Daemon-only test for existing official Unfr0zen v0.6.1 installations on Gen 3 (Diamond3). Feature behaviour on the earlier candidate tested on Nest firmware 6.4-8 (this v0.6.1-based candidate still requires hardware validation); other firmware is welcome for compatibility testing, not yet validated. Nest firmware and Unfr0zen versions are different. No new native patch, no maximum supply temperature read/write, no direct memory reads, no additional scheduled wakes.
## Before testing
- Have the official installer/recovery method available and confirm normal thermostat/Heat Link operation. Do not deploy during a critical heating period.
- Enable SSH, confirm your configured MQTT, Zigbee or Matter integration works, disable HA update automations and optionally disable its Unfr0zen update entity. The test daemon blocks its updater/OTA claims, not separate external installers.
- Download the matching [testing pre-release ZIP](https://github.com/Adam1986/unfr0zen/releases/tag/opentherm-testing-v0.6.1) (binary, SHA-256, source commit and scripts). Do not use the test package as a USB installer or OTA update. Verify the source commit and hash against GitHub. Extract together. Confirm official Unfr0zen v0.6.1 and Gen 3. Unsupported installs abort.
- Keep the thermostat physically accessible. The deployment scripts temporarily stop `nlsleepd` automatically in the same SSH session used for installation/rollback, wait until Monit reports it is stopped and its process has exited, and attempt to restart it at exit. No separate SSH session is needed.
## Install
Windows PowerShell: `.\deploy.ps1`

Linux: `sh deploy.sh`

Enter the Nest's IP address when prompted (for example `192.168.0.123`). No command-line arguments are needed for installation. Invalid addresses prompt again.
The script validates the local package before asking for confirmation. When prompted, wake the Nest by pressing its ring (do not change the setpoint), then press Enter on the computer and authenticate promptly. If an SSH key is already configured, OpenSSH can use it or a loaded SSH agent without a password prompt. If the bundled password helper can use the computer's existing Python/Paramiko installation and a previously verified host key, the script automatically asks for the password before waking the Nest. Otherwise it uses ordinary OpenSSH and asks for the password after waking. No extra command-line option, dependency installation or separate script is required. On first connection, verify the host key fingerprint before accepting it.

Raw SSH (no SCP or base64), checksum validation, verified original backup, replace only nestlocal, check running executable and Monit, attempt rollback on failure. The script attempts to restore normal sleep at exit, including on handled errors. A dropped SSH session, force-kill or power loss can prevent cleanup. If the deployment is interrupted or reports a sleep restoration warning, wake the thermostat, reconnect, inspect `monit summary` and confirm the deployment has finished before running `monit start nlsleepd`. If SSH becomes unavailable, use the official recovery procedure. No reboot needed. Never run two deployments concurrently. If an interrupted deployment leaves a deployment lock, do not remove it until you have confirmed no deployment is active and verified the thermostat's state; seek assistance if unsure.
The password pre-entry path uses hidden terminal input and holds the password in local process memory only; it is not saved in a file, command line, environment variable or log. Press Enter without a password to use SSH keys in that mode. The helper refuses unknown or changed host keys. If it is not available, the ordinary OpenSSH path still manages sleep automatically. Both authentication paths use the same installation and rollback commands.

## Verify
Confirm normal thermostat UI/heating, availability through your chosen integration (MQTT, Zigbee or Matter) and `monit summary`. Verify True Radiant vs Early-On and 0–5 h slider or Matter select as supported. OpenTherm entities require the correct system configuration; optional readings require evidence. Allow several native measurement cycles. Test DHW target only if supported; restore prior setting afterwards. Confirm sleep.
## Rollback
To return to official Unfr0zen, run the rollback script from the extracted ZIP:

Windows PowerShell: `.\rollback.ps1`

Linux: `sh rollback.sh`

Enter the Nest IP address, type ROLLBACK to confirm, wake the thermostat and authenticate when prompted. Sleep is managed automatically, as for installation. The script restores the verified original daemon stored on the thermostat; the test binary and its checksum are not needed for rollback. It does not modify native firmware or reset the thermostat. The original backup is retained and may be reused for subsequent installation if its manifest and native executable still match. If the official daemon is already running, rollback reports that no changes are necessary.

The restored official daemon provides its normal update capability (if the original installation included the official update engine). Verify normal thermostat and integration operation, then re-enable the update entity and any update automations you disabled for testing. Retained MQTT discovery from the test can remain; remove only test-created topics after confirming they are no longer published, never clear the entire MQTT tree. If SSH unavailable use official recovery.
## Feedback
Report generation, firmware, Unfr0zen version, equipment type, boiler model, observed entities, problems and native executable SHA-256 (`sha256sum /nestlabs/sbin/nlclient`). Include relevant `RemoteModulatingBoilerDiag` and `RethinkStateResults` records from `/media/log/nlevent`, including schema headers where present. Scrub identifiers; never share credentials or whole settings files. Different firmware may omit/change properties or log schema. No native binaries needed for initial tests.

## Nest firmware compatibility (versions other than 6.4-8)

The public test targets third-generation Nest Learning Thermostats. The OpenTherm and True Radiant behaviour has previously been tested on Nest firmware **6.4-8**. Other Nest firmware versions may work, but are not yet validated for these features. Upstream v0.6.1 automatically discovers native bindings; this is not a guarantee that every firmware exposes the same OpenTherm events or equipment properties. The Nest firmware version is separate from the Unfr0zen version (the installer still requires an official Unfr0zen v0.6.1 installation).

If your Gen 3 Nest runs a different firmware version, please report it even if everything appears to work. The native `nlclient` executable can help identify differences in equipment properties and OpenTherm event schemas. The following procedure copies the file for compatibility analysis; it does not flash firmware, modify `nlclient`, or install the public-testing daemon.

### 1. Identify the firmware and native executable

Note the Nest software version shown in the thermostat's technical information, then connect over SSH from your computer (replace the example IP with your own):

```sh
ssh root@192.168.0.123
```

Run these commands on the Nest:

```sh
monit stop nlsleepd
cat /etc/unfr0zen/version
sha256sum /nestlabs/sbin/nlclient
exit
```

Keep a copy of the version and SHA-256 output for your report. Sleep is temporarily disabled to keep the SSH transfer reliable; restore it immediately afterwards, including if the transfer fails or is cancelled.

### 2. Copy the native executable to your computer

Run the following **on your computer, not inside the Nest SSH session**, from a folder where you can save the file.

**Windows (Command Prompt / cmd.exe, not PowerShell):**

```bat
ssh -T root@192.168.0.123 "cat /nestlabs/sbin/nlclient" > nlclient.bin
ssh root@192.168.0.123 "monit start nlsleepd"
certutil -hashfile nlclient.bin SHA256
```

**Linux or macOS (terminal):**

```sh
ssh -T root@192.168.0.123 'cat /nestlabs/sbin/nlclient' > nlclient.bin
ssh root@192.168.0.123 'monit start nlsleepd'
```

On Linux, verify the downloaded file:

```sh
sha256sum nlclient.bin
```

On macOS, use:

```sh
shasum -a 256 nlclient.bin
```

Compare the local SHA-256 with the hash recorded on the Nest. They must match exactly (letter case does not matter). If they do not, do not submit the file; repeat the transfer. If any command fails or you cancel the transfer, reconnect and run `monit start nlsleepd` before doing anything else. Check `monit summary` if necessary. No SCP/SFTP server is required; the binary is streamed directly over SSH. Windows Command Prompt is used to avoid binary corruption caused by redirection in older PowerShell versions.

### 3. Report compatibility on GitHub

Open a [GitHub issue](https://github.com/Adam1986/unfr0zen/issues/new) titled `Gen 3 firmware compatibility – <Nest firmware version>`.

Include:

- Nest generation (Gen 3), exact Nest firmware version and Unfr0zen version.
- Native `nlclient` SHA-256 hash and whether any native patches are installed.
- Heating equipment type (radiant or forced air), OpenTherm or on/off control, and boiler model if applicable.
- Integration method (MQTT, Zigbee or Matter), and what works or does not work if you have tested the build.
- Relevant, sanitised `RemoteModulatingBoilerDiag` and `RethinkStateResults` event records, including schema headers when available.

The hash and report may be sufficient to identify an already-known version. Keep the verified `nlclient.bin` available for further analysis. If you have permission to redistribute the proprietary executable, compress **only** `nlclient.bin` into a ZIP named `nlclient-gen3-<firmware-version>.zip` and attach it to the issue. If you are unsure whether public redistribution is permitted, submit the report and hash first and ask the maintainer how to provide the file appropriately. Do not upload complete firmware images, settings files, credentials, serial numbers, or unsanitised logs.

Compatibility can then be investigated and, where necessary, implemented and tested against that firmware version. A submitted report or executable does not by itself establish support.

## Integration transport testing

MQTT discovery remains unchanged. Zigbee2MQTT must use the matching external converter from this branch (`integrations/zigbee2mqtt/nest-learning-thermostat.mjs`) and re-interview the Nest if the new cluster/endpoints are not visible. Existing pairings should not be deleted by default. OpenTherm diagnostics use vendor cluster 0xfc02 and preserve null readings. Matter uses named temperature endpoints and Mode Select choices (not sliders) for native settings, plus a read-only vendor diagnostics cluster 0xFFF1FC02 attribute 0 containing JSON scalars. Generic Matter controllers do not automatically create entities for arbitrary vendor attributes. For Home Assistant, an experimental companion component is included below; end-to-end Matter testing is not yet complete. No new scheduled wake or Heat Link request is added by the OpenTherm changes. The v0.6.1 upstream Matter motion endpoint is retained; the True Radiant endpoint is 54 in this candidate (51 in the earlier unreleased test). Refresh the Matter device if upgrading from the earlier candidate; do not delete an existing pairing by default. Firmware compatibility and radio reporting need physical validation.

### Matter-only diagnostics in Home Assistant (experimental)

Standard temperature endpoints and the True Radiant switch/Mode Select controls use the existing Matter integration. For remaining metrics, copy `integrations/home-assistant/custom_components/unfr0zen_matter` into Home Assistant's `/config/custom_components/`, restart Home Assistant, and add the **Unfr0zen Matter OpenTherm Diagnostics** integration. Select the paired Nest. This component listens to the existing Matter client's raw attribute events; it does not issue reads, poll, open another connection, require MQTT, or schedule thermostat wakes. It does depend on the Matter server forwarding the vendor-specific attribute, which must be verified on real hardware. If the companion reports unavailable, inspect the node's diagnostic attributes for `1/4294048770/0` (hex cluster 0xFFF1FC02) and report Matter server/HA versions. Reload the companion after reloading the existing Matter integration. Remove the component if returning to official firmware. Do not claim support for arbitrary Matter controllers.
