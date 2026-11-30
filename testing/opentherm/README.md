# OpenTherm and True Radiant public testing (Gen 3)
**Experimental, not an official release.** Daemon-only test for existing official Unfr0zen v0.6.0 installations on Gen 3 (Diamond3). Feature behaviour tested to date on Nest firmware 6.4-8; other firmware is welcome for compatibility testing, not yet validated. Nest firmware and Unfr0zen versions are different. No new native patch, no maximum supply temperature read/write, no direct memory reads, no additional scheduled wakes.
## Before testing
- Have the official installer/recovery method available and confirm normal thermostat/Heat Link operation. Do not deploy during a critical heating period.
- Enable SSH, confirm your configured MQTT, Zigbee or Matter integration works, disable HA update automations and optionally disable its Unfr0zen update entity. The test daemon blocks its updater/OTA claims, not separate external installers.
- Download the matching successful ARMv7 Actions artifact (binary, SHA-256, source commit and scripts). Verify the source commit and hash against GitHub. Extract together. Confirm official Unfr0zen v0.6.0 and Gen 3. Unsupported installs abort.
- SSH as root and run `monit stop nlsleepd`, then exit. On any failed connection or cancelled installation, reconnect and run `monit start nlsleepd`.
## Install
Windows PowerShell: ` .\deploy.ps1 -NestIP 192.168.0.123 ` (substitute your IP).
Linux: `sh deploy.sh 192.168.0.123`.
Raw SSH (no SCP or base64), checksum validation, verified original backup, replace only nestlocal, check running executable and Monit, attempt rollback on failure. Normal sleep restored at exit. No reboot needed. Never run two deployments concurrently.
## Verify
Confirm normal thermostat UI/heating, MQTT availability and `monit summary`. Verify True Radiant vs Early-On and 0–5 h slider as supported. OpenTherm entities require the correct system configuration; optional readings require evidence. Allow several native measurement cycles. Test DHW target only if supported; restore prior setting afterwards. Confirm sleep.
## Rollback
Stop sleep as above. Windows: `.\deploy.ps1 -NestIP 192.168.0.123 -Rollback`; Linux: `sh deploy.sh 192.168.0.123 rollback`. Verified original daemon restored; backup retained. Verify HA and normal operation and re-enable update entity/automations if desired. Retained MQTT discovery from the test can remain; remove only test-created topics after confirming they are no longer published, never clear the entire MQTT tree. If SSH unavailable use official recovery.
## Feedback
Report generation, firmware, Unfr0zen version, equipment type, boiler model, observed entities, problems and native executable SHA-256 (`sha256sum /nestlabs/sbin/nlclient`). Include relevant `RemoteModulatingBoilerDiag` and `RethinkStateResults` records from `/media/log/nlevent`, including schema headers where present. Scrub identifiers; never share credentials or whole settings files. Different firmware may omit/change properties or log schema. No native binaries needed for initial tests.

## Integration transport testing

MQTT discovery remains unchanged. Zigbee2MQTT must use the matching external converter from this branch (`integrations/zigbee2mqtt/nest-learning-thermostat.mjs`) and re-interview the Nest if the new cluster/endpoints are not visible. Existing pairings should not be deleted by default. OpenTherm diagnostics use vendor cluster 0xfc02 and preserve null readings. Matter uses named temperature endpoints and Mode Select choices (not sliders) for native settings, plus a read-only vendor diagnostics cluster 0xFFF1FC02 attribute 0 containing JSON scalars. Generic Matter controllers including HA do not automatically create entities for arbitrary vendor attributes: full controller-side mapping is still required. Matter testing is not yet complete. No new scheduled wake or Heat Link request is added. Firmware compatibility and radio reporting need physical validation.
