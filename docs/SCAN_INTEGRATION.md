# Directory scanning

Baseline: [QuinnTang74/3106]([link removed]),
commit `ece4b421e0d1c7c01ded76baed241e9a925c4c1d` (GPL-3.0).
Compared `AppDataBrowserView.swift`, `ContainerStore.swift`, `Pathleak.swift`
and `mcm_bridge.m`. The directory/inode implementation already shared this
lineage; the important behavior restored is the filesystem supplement when
no LaunchServices catalog is available, even if API/MCM found some apps.
A partial MCM result cannot establish complete directory coverage.

5013 changes:

- Keep direct directory listing first, including valid empty directories.
- Preserve the configured inode range (default 1–2,000,000). Sampling sparse
  allocations cannot establish a safe reduced ceiling, and could miss folders.
- Scan disjoint inode ranges with at most four workers. Each reuses its own
  fsid and path buffer. Merge in inode order and deduplicate canonical aliases.
- Check cancellation every 128 inodes; emit serialized monotonic progress
  every 4,096 inodes per worker and report actual work on cancellation.
- Remove the second C `bad_query_list` sweep: it uses the same `fsgetpath`
  operation and range. Remove repeated caller fallbacks for the same reason.
- Keep traversal grants active for the full enumeration call.
- Serialize filesystem discovery for Files/Cleaner and recheck the existing
  10-second positive-result cache after waiting. Cancelled and empty results
  are not cached; refresh invalidates the generation so in-flight work cannot
  repopulate an invalidated cache. Filesystem/private-service work stays off UI.

Existing 5013 fixes for denied directory reads, unresolved installed-app rows,
validated container identities and catalog persistence remain in place.
This does not change OS support or grant new filesystem permissions.

Validation: `bash Tests/run_policy_tests.sh` on macOS/Xcode exercises the real
scanner with an injected resolver: full exactly-once coverage, sparse tail
entries, prefix boundaries, aliases, serial/parallel equivalence, monotonic
progress, singleton ranges and bounded cancellation. No private services are
mocked into reporting successful device access.

Device measurement still required: compare first scan, warm reopening,
simultaneous Files/Cleaner requests and explicit refresh with the same apps
and permissions. The `pathleak: range=... paths=... cancelled=... elapsed=...`
log records elapsed scan time. Verify directory counts against the baseline,
especially directories after large inode holes. No speedup ratio has been
measured on Windows, and inode search remains bounded by the configured range.

## Installed-app reconciliation (2026-11-19)

Compared [kolbicz/WQFiles]([link removed]),
commit `985cf765cdf3bd4cb88da15de3f7d928664efae6` (GPL-3.0-or-later).
`WQLaunchServices.m` keeps UUID container paths even when its parser cannot
pair them with an identity; its comment documents an installed app omitted
on iOS 26.5. The Swift reader now preserves these bounded path hints too.
Hints never create bundle-ID mappings. Only existing authoritative mappings
or live container metadata can identify the supplementary directory; other
directories remain unidentified and read-only.

- A nonempty compact catalog is first-paint data, not proof that all installed
  apps were found. Files always reconciles it with fresh API metadata.
- Progressive publications merge results, including installed apps whose
  container path is not yet resolved. Explicit refresh also checks app-bundle
  metadata and requests only missing container identities through MCM.
- With a catalog, probe only extra application paths from the already-read
  store, up to 4096; do not start a whole-device inode sweep for this supplement.
- Refresh always removes the compact catalog but keeps the remembered store
  directory. Worker lookups inspect its sibling stores for a newer database.
- Store reads are bounded and copied, and check device/inode, size and
  nanosecond modification time before and after reading before caching.
- Cache format version 2 invalidates old catalogs built without these hints.

`Tests/main.swift` adds real CSStore byte fixtures for unpaired/conflicting
paths and partial-catalog/API merge regressions, including `kgvn`. The existing
macOS policy harness runs them. Local Windows validation is limited to syntax
and diff checks; Swift/Xcode execution and the missing-app report still require
a macOS build and device verification. OS support and patch restore guards
are unchanged.
