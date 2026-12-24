# AirLift integration

## OS routing in this source tree

| OS | Backend | Setup / scope |
| --- | --- | --- |
| 15.0–15.7.x | Legacy MHA | Existing limited app-container mode |
| 17.0–17.7.x, 18.0–18.7.1 | Kernel | Existing kernel chain; no pairing |
| 18.7.2–18.7.10 | AirLift | Pairing + LocalDevVPN; limited transfers |
| 26.0–26.6.1 | bad_query | Existing direct-access mode |
| 26.6.2–26.7.2, 27.0–27.2.1 | worse_query | App Group signing; no pairing |
| 16.x, 18.7.11+, 26.7.3+, 27.2.2+, 27.3 beta, other unmapped versions | Unavailable | No automatic override |

The version ranges implement the operator's release matrix. They are not new
on-device verification claims. In particular, the 27.3 beta build previously
hardcoded in the project is now rejected. AirLift support does not enlarge the
kernel exploit range.

## Available AirLift flow

On the AirLift OS range, Home and Settings link to AirLift. Files and other
local-device sections present the same limited-mode controls. System-group
flags remain false; local transactional patch entry points reject this mode.
Repository browsing remains available.

1. Import the device's `.mobiledevicepairing`, `.mobilepair`, `.mobilepairing`
   or `.plist` file. File-open delivery is also routed to the pairing importer.
2. Enable Developer Mode, connect LocalDevVPN, and install/open Apple Books.
3. Run the explicit test. The native canary operation writes a temporary file
   to `/var/tmp`, reads it back and cleans up. Readiness is shown only if the
   bytes match **and** cleanup succeeds. This is not a permanent sandbox grant
   or a probe of every destination's permissions.
4. For an explicit transfer, select a flat folder and an existing destination.
   Up to 64 ordinary files and 64 MB total are staged, with symlinks, hidden
   files, nested directories and path traversal rejected. Allowed targets are
   under `/var/mobile/Documents/`, `/var/mobile/Library/Caches/` or application
   data containers. The existing risk-confirmation hold is required.

AirLift reports transfer completion separately from verification: this API
does not read back every destination file and cannot create automatic original
backups or provide transactional rollback. An error may follow a partial
transfer. The UI says this before the user confirms and after sending files.
Cleaner, migrations, original-backup-dependent patches and protected system
features have not been ported to a remote filesystem API.

## Storage, lifetime and responsiveness

Pairing is read with a 1 MB bound, checked as a complete Lockdown or Remote
Pairing plist, and written atomically with complete file protection under
Application Support/AirLift. This directory is excluded from device backups.
Parsing is a structural check; only the live service authenticates the record.
Private key values are not logged or placed in the shareable Documents folder.
An invalid import does not replace the existing record.

Imports coordinate with file providers and retain security-scoped access.
Native operations and pairing mutations use one serial background queue and
cannot overlap. The UI stays available while a session runs; a session is not
declared cancelled while its native worker can still write. Keep the app open
until completion. Upstream per-connection timeouts apply; this integration
does not impose an unsafe timeout that unlocks a second write while the first
one is still active.

## Build and verification

Before building locally, run `python3 scripts/fetch_airlift.py`. CI restores
the same commit and verifies SHA-256 before any app build. The upstream static
library targets iOS 18. The Xcode build packages it as `AirliftRuntime.framework`
and embeds it with CodeSignOnCopy. The host does not link it or list it as a
load-command dependency. A guarded `dlopen` loads it only for AirLift work.
The host-exported Grappa callback is retained explicitly by link flags.

Run `python3 Tests/run_airlift_tests.py` and `bash Tests/run_policy_tests.sh`
on a host with Swift. CI also builds the complete app and verifies that the
host has no AirLift load dependency, the runtime is present, and required
symbols are exported. These checks must pass before an IPA can be released.

Local environment: Windows without Xcode/Swift. Syntax/project parsing,
localization consistency, native artifact hashes and native ABI inspection
can run here; the iOS build, actual Swift test execution, signing and physical
iPhone/iPad sessions still require validation. Verify launch on iOS 15/17 as
well as canary/cleanup, import replacement, transfer failure, device lock,
foreground/background and repeated operations on the target 18.7.x versions.
