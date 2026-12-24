# AirLift native dependency

Source: [Mak5er/AirCard-iOS](https://github.com/Mak5er/AirCard-iOS/tree/40640c4d827aeab8d798285b57d24fcf6be070d0),
commit `40640c4d827aeab8d798285b57d24fcf6be070d0` (MIT, included in `LICENSE`).
`GrappaHelper.h` and `GrappaHelper.m` are copied unchanged from `ios-app/`.

Restore the upstream device/simulator static library and headers with
`python3 scripts/fetch_airlift.py`. All seven files have pinned SHA-256 hashes;
modified downloads fail verification. The generated XCFramework directory is
ignored to avoid checking 133 MB of binaries into the source repository.

`scripts/build_airlift_runtime.sh` packages the selected static slice as an
embedded iOS-18 dynamic framework during the Xcode build. The iOS-15 host only
uses the runtime loader in `airlift_bridge.m`; it does not link this framework.
The native library delegates Grappa token generation to the host's exported
`ALGetGrappaToken`. The host link flags retain and export that symbol.

Full native source and nested dependency source/license files are available at
the pinned upstream commit, under `rust-core/`. This wrapper does not modify
the native library's file-operation implementation.
