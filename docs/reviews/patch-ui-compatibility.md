# UI and patch compatibility update

- The compact navigation dock has an opaque safe-area shelf. Scrolling and overscroll stay behind it; the scan banner reserves space above the dock. Only the selected dock pill animates when switching sections, honoring Reduce Motion.
- Apply, restore (unpatch), reset and export share a store busy lease. Device transactions and receipt reads are serialized, so overlap detection and journal writes cannot race between detail screens. Actions wait for the initial receipt lookup, and the HUD identifies the current operation.
- Historical note: `.3016` was once treated as an alias for the 3105PATCH envelope. Since 5013 3.2.11 it is intentionally excluded from local import, Files picker and Open In because no representative external fixture was available.
- New `.5013` packages use schema v4 and `5013PATCH` magic. AES-GCM payload authentication covers package ID, schema, password flag, key wrapping version, salt, iteration count, wrapped/public key and key fingerprint. Schema/magic substitution and downgrade are rejected. Password-free packages still contain their content key and provide no author authenticity or confidentiality.
- Legacy files keep their schema when edited/synchronized and their extension on local import. Imports without a source filename use `.3106` for v1-v3. Existing `.5013` files upgrade on edit/workspace sync; existing password wrappers remain readable without asking for the password again.
- Unpatch restores this app's saved transaction backup; it cannot recover a pre-patch original from a package alone or from another app's missing journal.

## Validation

`Tests/run_patch_tests.sh` runs on macOS in the IPA workflow before building. It covers password/public round trips, cached-key decode, changed package ID/ciphertext/KDF metadata, schema downgrade, v1-v3 compatibility and password-preserving upgrade. Windows checks validate plist structure, language key parity and diff whitespace. Swift compilation, UIKit layout and device apply/unpatch require macOS/iOS verification.

Device checks: scroll each tab to bottom and overscroll; change tabs repeatedly; enable large text/Reduce Motion; show/hide keyboard; import each supported extension; apply then unpatch with unchanged and modified targets; confirm concurrent actions stay disabled; reopen after a successful patch and confirm restore is available.

## Patch and restore follow-up

- Backup/hash work uses at most four workers (also capped by CPU count), keeps journal order, and releases autoreleased Foundation objects after each file. This caps concurrent file descriptors and streaming buffers for large rule sets; no device speedup has been measured yet.
- Streamed original/recovery copies preserve POSIX rwx permissions and the available file-protection class. Restore and rollback previously copied the hard-coded 0644 backup mode onto the target.
- Access/I/O failures while capturing apply originals or restore recovery snapshots abort instead of being interpreted as a missing file.
- Preparation failures remove their unused transaction directory before any target write; prepared journals remain available for recovery.
- The macOS patch test runner now also compiles the production transaction and BackupCenter implementation. Temporary-directory fixtures exercise 32 mixed-size files, including empty/new files, failed apply, failed restore, recovery of runtime edits, corrupted backups, file modes, and the verified writer branch. Only device sandbox grants are stubbed. These Swift tests are configured in CI and have not run on this Windows host.

## 3.2.9 dock correction

The 3.2.8 opaque shelf addressed content showing through the material but did not reliably reserve the bottom of every nested navigation viewport. `AppDockLayout` now places navigation content and the dock in a VStack as siblings: the dock keeps its intrinsic height, the content takes the remaining height and clips overscroll at that boundary. There is no fixed screen-dependent bottom padding. Nested file action bars retain their own inset inside the reduced viewport.

The dock uses equal-width labeled buttons. iOS 26+ uses Apple's native glass effect, older systems use ultra-thin material, and Reduce Transparency uses an opaque surface. The eight simulator fixtures compile the production layout/surface and verify the final row bounds against both the scroll viewport and dock/action-bar boundary. They cover layout primitives; on-device testing of all feature screens remains useful.
