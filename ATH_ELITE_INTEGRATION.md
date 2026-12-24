# ATH ELITE integration

Merged from `ATHIOS_FINAL-fixed.zip` into the 5013/3013 source:

- Keychain-backed ATH ELITE license login gate
- ATH API verification SDK and response validation
- ATH ELITE login screen and supplied ATH logo as login/app icon branding
- Product display name and unsigned IPA workflow renamed to ATH ELITE
- Main UI reduced to two tabs: **Feature** and **Account**
- Account tab contains **Account**, **License**, and **Verified Device** sections matching the ATHIOS style
- Legacy 5013 feature modules remain in source for compatibility, but are not reachable from the main UI

The bundle identifier remains `bannei.id.vn` so existing signing/App Group configuration is not silently broken. Build and device validation must be performed on macOS/Xcode.

## Online maintenance sync

The project now includes `MaintenanceSyncService`, `MaintenanceModels`, and `MaintenanceStatusView`. When `ATHMaintenanceAPIBaseURL` is set in `Info.plist`, the app registers a device session and polls the Cloudflare Worker every 10 seconds while the app is active. It receives maintenance state and server-managed Feature button names, then acknowledges allow-listed commands.

Patch and restore commands are authenticated and downloaded into `Application Support/ATHMaintenance` with a timestamped backup of any existing staged file. A running signed iOS app cannot rewrite its own sealed bundle; this integration therefore stages packages safely and does not claim to mutate the installed IPA directly. Existing app-specific patch services can consume the staged package after target validation and backup checks.

Set `ATHMaintenanceAPIBaseURL` to the deployed Worker URL before building. No Xcode/macOS compiler is available in the current environment, so source-level integration was completed but compile/sign/IPA validation remains required on macOS.

The matching backend package is `ATH_ELITE-cloudflare-control.zip`; its `DEPLOY.md` contains the Wrangler commands for D1, R2, the admin secret, migration, and deployment.
