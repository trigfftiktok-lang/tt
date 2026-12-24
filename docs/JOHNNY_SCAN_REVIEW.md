# Targeted container lookup review

Reviewed 2026-11-16:

- [0xjohnnydev/3105]([link removed]),
  commit `90ab4dd35823d58de10e6b8b78236e0e7e1ad32b`.
- [0xjohnnydev/FilzaSlop]([link removed]),
  commit `9e8867bb031eea5649fa881e2ebf26ae03ca2a3b`.

3105's patch resolver directly queries the single bundle ID through MCM.
FilzaSlop's MCM integration retains leases and uses direct class-2 lookups.
Its README documents that the MobileHouseArrest path needs matching bundle
and CodeDirectory identifiers `com.apple.mobile.MobileHouseArrest`; an ordinary
5013 signing identity does not automatically gain that access. This is not
evidence that copying a scan loop alone reproduces device performance.

5013 already retains and validates MCM leases and persisted container paths.
The cold path could nevertheless discover daemon containers to locate the
LaunchServices store, read its database, build a containermanager index and
eventually scan metadata for every app after a direct MCM miss.

Changes made here (independent implementation; no new upstream exploit copied):

1. Keep validated persistent path-cache hits first.
2. Add a lightweight `LSApplicationProxy` lookup for the requested bundle ID,
   checking the returned identifier and using only `dataContainerURL`. Do not
   load icons, names, the app bundle, or the entire installed-app catalog.
3. Try the signature-validated compact catalog and targeted MCM query.
4. Only after these fail, discover/parse the full LaunchServices store, build
   the container index or scan filesystem metadata. Remove the redundant
   reverse-index lookup; both maps come from the same index builder.
5. Every candidate still passes the app-data-root/UUID directory checks and
   live device/inode validation. The transaction retains required grants and
   original file backup/hash/restore behavior. No arbitrary candidate is
   accepted merely to make discovery appear successful.

`ContainerPathLookup` regression cases verify lazy evaluation, skipping full
discovery after an accepted target, rejecting stale/inaccessible candidates
and proceeding to later candidates only when needed. Run
`bash Tests/run_policy_tests.sh` on macOS/Xcode; Windows checks are syntax-only.
Use existing `patch.apply: resolved ... ms` versus `file transaction ... ms`
logs to distinguish discovery cost from backup/copy/hash work on hardware.
First patch may still be slow when every direct lookup fails or the payload
is large; no device speedup factor has been measured.

UI references:

- [Apple: Adopting Liquid Glass](https://developer.apple.com/documentation/technologyoverviews/adopting-liquid-glass)
- [Apple: tabBarMinimizeBehavior](https://developer.apple.com/documentation/swiftui/view/tabbarminimizebehavior(_:))
- [Apple: enabling Developer Mode](https://developer.apple.com/documentation/xcode/enabling-developer-mode-on-a-device)
