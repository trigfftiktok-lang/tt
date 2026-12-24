# Pairing / JIT integration review

Historical investigation note. The initial absence of AirLift described below
has been superseded by [the implemented AirLift integration](AIRLIFT_INTEGRATION.md).
That document records current behavior, build steps and remaining validation.

Reviewed 2026-11-16 after the request to import a pairing file on OS versions
outside the existing direct-access backend ranges.

## Findings for 5013

### Correction: AirLift pairing is a separate file-operation backend

The initial review below focused on debugger/JIT pairing and was incomplete
for the user's actual compatibility requirement. On clarification, the user
provided the intended 3.2.14 build 33 release matrix: iOS 18.7.2–18.7.10 needs
AirLift, whereas iOS 26.6.2–27.2.1 is intended to use direct access without
AirLift/pairing. iOS 27.3 beta has not been tested according to that matrix.
These are user-supplied requirements, not device verification performed here.

[AirCard-iOS]([link removed])
implements on-device file operations through `AirliftFFI`, AirTraffic and a
loopback tunnel, including imported pairing records. This is distinct from
enabling JIT and is directly relevant to a potential 5013 fallback.
[AirliftSilence-iOS]([link removed])
also demonstrates the distinction: its file verification path extends the
Rust backend rather than treating pairing as a debugger-only feature.

The [upstream AirLift PoC]([link removed])
demonstrates new-file writes and indirect readback, with explicitly bounded
path/build claims. It must not be taken as proof of arbitrary local filesystem
access, arbitrary overwrites, or MobileGestalt support. AirCard documents its
own compatibility limits, including a patched AirLift path on iOS 27.2 beta
3 and newer. That restriction is separate from 5013's direct-query backends.

The local checkout currently has no AirLift integration. Its support policy
also differs from the supplied release matrix: kernel support ends at
18.7.1, 26.6.2+ within 26.6 has no backend, and 27.3 beta 1 is explicitly
allowed. Do not extend the kernel range to 18.7.10 to hide the missing AirLift
backend. Do not advertise a successful integration based on an import screen.

For the requested fallback, investigate and implement AirLift's actual
transport/file operations and their limitations first. The JIT-only findings
below remain applicable to debugger integration, but do not rule out AirLift.

5013 currently obtains access through `SandboxAccess` and checks its verified
OS/build ranges through `ExploitSupportPolicy`. File operations use local
filesystem paths, sandbox grants and, where supported, kernel access. There
is no JIT compiler, executable-memory allocator, debugger client, pairing
transport or RSD tunnel in this source tree.

Enabling JIT is therefore not an implementation of the missing filesystem
backend. Importing a pairing record must not change `isSupported`, make
`KernelExploit.hasSandboxAccess()` succeed, or unlock system-write features.

No pairing/JIT feature has been added as part of this review. In particular,
there is no import-only screen reporting that unsupported OS builds now work.

## Related repositories examined

- [StikDebug README]([link removed]):
  debugger/JIT enabler for iOS 17.4+, targeting apps signed with
  `get-task-allow`; pairing, Developer Mode and a working device tunnel are
  separate prerequisites. Its current documented setup uses LocalDevVPN.
- [StikJIT integration guide]([link removed]):
  embedded self-JIT requires a separate helper process. Attaching the host to
  itself can deadlock. Blocking preparation and attachment belong on a serial
  background queue in that helper, with progress and actual errors returned to
  the host. iOS 26 executable-memory preparation requires a matching protocol
  in the target application's allocator.
- [StikJIT 2.0.1 API]([link removed]):
  the public activation API takes a target PID, pairing-file URL and DDI paths;
  a preparation result concerns the developer environment, not sandbox access.
- [StikJIT build requirements]([link removed]):
  the framework supports iOS 17.4+, and recommends Xcode 27.1+; 5013 currently
  builds with Xcode 26.0.1 and supports iOS 15. Embedding the current framework
  requires a deliberate build/deployment compatibility change.
- [SideStore pairing manager]([link removed]):
  imports and selects protocol-specific records. A successfully parsed record
  is distinct from an authenticated, reachable device service.
- [idevice]([link removed]): provides separate protocols
  for pairing, tunnels, debugging, installation and file access. Using a
  pairing record alone does not implement these services in 5013.
- [House Arrest API]([link removed]):
  requests access to a specific application's container/documents and returns
  an AFC connection. Request transmission must be followed by checking the
  service result. This is a potential distinct backend for service-exposed
  application data, not proof that protected system paths are writable.

## Applicable implementation direction

For service-only access separate from AirLift, investigate a separate
pairing-backed transport using idevice's installation-proxy/House Arrest/AFC
services. List only what the authenticated service actually exposes, model
remote files separately from local paths, and advertise capabilities after
live probes. Existing local `FileManager`/`stat`/sandbox-grant calls cannot be
pointed at an AFC path as if it were a local mounted directory. System patch,
Gestalt and cleaner permissions need independent evidence and must retain
their current gates.

For a separate JIT-enabler product feature, select the target application,
establish its runtime identity and debugger eligibility, then integrate the
actual debugger/tunnel/DDI flow. Do not attach 5013 to itself. On iOS 26,
script compatibility belongs to each target app; applying a universal script
does not retrofit a JIT allocator into arbitrary software. Opening an external
StikDebug URL is only a handoff, not confirmation that JIT became ready.

Pairing imports would require bounded file reads, protocol-aware validation,
security-scoped/coordinated file access, protected atomic storage, replacement
and deletion, and no secret values in diagnostics or exports. Connection and
service probes must run off the main queue with bounded timeouts. Verify on
real iPhone/iPad hardware before advertising a supported OS/device range.
