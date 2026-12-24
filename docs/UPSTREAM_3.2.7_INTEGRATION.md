# 3106 v3.2.7 integration into 5013

Reviewed on 2026-11-19 against QuinnTang74/3106 tag `v3.2.7`, peeled commit
`7ea02d11a13b55fa43afd744637773c9c7d07aa1` (GPL-3.0). The initial 5013 integration is `3.2.16` (build 36); the
`3.2.17` (build 37) follow-up adds startup scan readiness guards. Upstream's
application version and bundle identifier do not replace this project's identity.

## Integrated behavior

- Add Korean using the upstream catalog, adapting branding and translating
  5013-only features. Check duplicate keys and printf argument signatures in
  all four locales, in addition to matching key sets.
- Adopt the five-candidate, OS-major-specific grant preference and move token
  verification inside the Caches swap window. A pre-grant metadata denial is
  no longer a terminal access result. Verification rejects nonregular targets,
  distinguishes read-only access and cleans up every successful write probe.
- Feed actual background probe outcomes into query-backend readiness. Keep
  cold filesystem/service work off the main thread.
- Retry a checked directory read once on a genuine permission denial. Do not
  retry entire mutating operations or patch transactions. Preserve a second
  nonpermission error and release the renewed token on every exit.
- Export a bounded 50-entry sandbox-grant record containing numeric outcomes
  and coarse scopes. The new ring does not retain paths or bundle identifiers.
- Bound stable plist reads; preserve an unchanged binary Date at its original
  precision, and refuse XML serialization that would silently lose fractions.
- Preflight and snapshot SQLite sidecars before a database restore. Verify
  state, clear stale WAL/SHM data and recover the main/sidecar state on failure.
- Enable only the exact upstream-supported 27.3.0 beta 1 build `24C5037i`.
  Keep 5013's existing older-system and service-backed capabilities separate.

The upstream patch services, app identity, deployment target and backend enum
were not substituted wholesale: that would remove local serialization,
progress, original-file checks, iOS 15 support and AirLift capability gates.
Speculative parser-to-identity layouts were not added; unpaired container paths
remain location hints rather than guessed write targets. Wi-Fi transfer, chmod,
region presets and the redesigned upstream onboarding are outside this repair.

## Verification

The macOS workflow runs the existing policy, transaction, scanner, logger,
AirLift and simulator suites, plus new read-retry/diagnostic, native grant
verification, plist-precision and real SQLite WAL restore regressions. It then
builds the full iPhoneOS target and packages an unsigned IPA. These tests do
not simulate a successful exploit or establish physical-device compatibility
for an untested build. The reported kgvn/patch behavior still needs a device
retest using the new build stamp and diagnostics.
