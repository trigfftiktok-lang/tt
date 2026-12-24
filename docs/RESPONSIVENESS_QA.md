# Responsiveness regression checks

The fixes cover shared logging and catalog refresh paths on iPhone/iPad, iPad
sidebar section retention, and motion/transparency preferences. They do not
establish the cause of a particular device hang without a device trace.

## Automated check (macOS / Xcode)

Run `python3 Tests/run_log_responsiveness_tests.py` from the repository root.
The build workflow also runs this check before building the IPA. It compiles
the production logging section of `Utils.swift`, removing only the unused
UIKit import, and verifies:

- 50,000 messages while main is busy produce one bounded UI publication.
- Subsequent batches keep the newest messages after history reaches capacity.
- Clearing logs discards pending messages, including before a scheduled flush.
- Very large ASCII and Unicode messages stay bounded.
- Eight concurrent producers can append 40,000 messages safely.
- Fully stalled capture and console pipes return without blocking the caller.

The history retains up to 1,000 entries with up to 4,096 UTF-8 bytes per entry.
Output is best effort: old pending entries and writes to a full diagnostic pipe
are discarded. This bounds logging even when the UI or console is unavailable.

## Opt-in developer diagnostics

Settings → Developer → Developer mode controls detailed app diagnostics,
separately from both experimental features and system iOS Developer Mode.
Enable it before reproducing the action. Swift `log()` calls then include
elapsed seconds, a Unix timestamp, `#fileID`, `#line` and `#function`; native
stdout/stderr receives timing with a `native:0` marker because it has no Swift
call site. Existing operation durations/errors remain part of the messages.
Disabling this switch retains baseline app logs without detailed metadata.

Logs includes All / Diagnostics (dev) filters. Settings and Logs can prepare
and share a `.log` file containing a snapshot of all retained entries (including
the pending publication batch), app/OS/backend details and up to 256 KiB of the
existing scan-diagnostics file. Preparation and file I/O run on a serial utility
queue; sharing occurs only after the person taps the button. Exports have unique
filenames and keep at most ten generated files in the app's temporary directory.
In-memory history still covers only the latest 1,000 entries in the current
process; enabling this switch is not automatic recording across app relaunches.

The logger regression fixture additionally covers enable/disable behavior,
timing and call sites, concurrent detailed producers, snapshots before the UI
flush, export content/retention and UTF-8 byte limits. Run the macOS test and
verify sharing on iPhone/iPad before release. On device, enable diagnostics,
reproduce a slow patch or scan, open Diagnostics (dev), share and inspect the
file. Check switching off stops detailed fields while ordinary error logs remain.

## Device checks still required

Run on both iPhone and iPad with the affected iPadOS/iOS version:

1. Switch repeatedly between Files, Cleaner, Search and Home during a scan.
   On iPad, revisit sidebar sections and verify existing navigation is retained
   rather than starting a fresh scan every time.
2. Refresh Files while Cleaner is scanning, and vice versa. Navigation,
   scrolling and Settings must continue responding while refresh waits.
3. Open live logs during repeated scans, clear them during a burst, and leave
   the app running for at least 30 minutes. Check memory stabilizes and that
   the newest entries remain visible once history reaches capacity.
4. Background/foreground the app repeatedly, then rotate iPad and use Split
   View. Verify touch input and modal presentation remain functional.
5. Toggle Reduce Motion and Reduce Transparency in Accessibility. Check dock,
   toast appearance/expansion/dismissal/drag, screenshot previews, Gestalt info
   expansion and risk confirmation. Hold-to-confirm still requires 1.2 seconds.
6. If a freeze persists, capture the main-thread stack in Xcode and export
   device diagnostics with the screen, last action, OS version and build.

Current local environment: Windows without Swift/Xcode. The macOS logger
stress check, iOS build and device checks have not been run locally.

## Shared documents and MHA-C2

On macOS, run `python3 Tests/run_external_document_tests.py`. The workflow runs
this regression check before the iOS build. It exercises production inbox,
queue, classification, merge and directory-reader code, including duplicate
delivery, same-named files, failed sources, metadata-only apps and denied reads.

Device checks still required:

1. Share each supported package from Files with 5013 terminated, then already
   open. Repeat with an iCloud/provider file, a password-protected patch, two
   same-named files and several files queued behind a password prompt.
2. Verify each import opens its visible destination, ordinary files appear in
   Received Files, and imported backups wait for explicit restore.
3. Share while Settings, Logs or a patch editor is presented. Utility sheets
   should close; an editor must wait for dismissal before import presentation.
4. Open Files before kernel access is ready, then enable access. Retry denied
   folders after granting access. Distinguish unresolved containers from empty
   readable directories; installed-app rows must remain visible during scans.
5. Compare scan diagnostics on a first scan, cached reopening and explicit
   refresh with the same device/app set. Verify duplicate API/MCM candidates
   do not reappear in the later MHA pass. No speedup ratio is established by
   the Windows syntax checks.
