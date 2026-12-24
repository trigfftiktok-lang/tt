#!/bin/bash
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT
cp "$ROOT/Tests/verify_grant_main.swift.txt" "$TMP/main.swift"
swiftc -O -swift-version 5 \
  "$ROOT/ThreeOneOSSix/helpers/GrantRetry.swift" \
  "$ROOT/ThreeOneOSSix/helpers/SandboxDiagnostics.swift" \
  "$TMP/main.swift" -o "$TMP/grant-tests"
"$TMP/grant-tests"
python3 "$ROOT/Tests/run_access_readiness_tests.py"
