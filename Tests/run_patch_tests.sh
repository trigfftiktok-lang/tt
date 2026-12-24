#!/bin/bash
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT
cp "$ROOT/Tests/verify_patch_main.swift.txt" "$TMP/main.swift"
# Preserve assertion messages and source locations when a fixture fails in CI.
swiftc -g -Onone \
  "$ROOT/ThreeOneOSSix/helpers/PatchProjectModels.swift" \
  "$ROOT/ThreeOneOSSix/helpers/PatchPackageCodec.swift" \
  "$ROOT/ThreeOneOSSix/helpers/PatchWorkspaceService.swift" \
  "$TMP/main.swift" -o "$TMP/patch-tests"
"$TMP/patch-tests" "$ROOT/Tests/Fixtures"

# Use the production transaction engine and backup writer; only sandbox grants
# are stubbed because desktop temporary directories need no device exploit.
cp "$ROOT/Tests/verify_patch_transaction_main.swift.txt" "$TMP/main.swift"
swiftc -O \
  "$ROOT/ThreeOneOSSix/helpers/PatchProjectModels.swift" \
  "$ROOT/ThreeOneOSSix/helpers/PatchTransaction.swift" \
  "$ROOT/ThreeOneOSSix/helpers/BackupCenter.swift" \
  "$ROOT/ThreeOneOSSix/helpers/SQLiteSidecarPolicy.swift" \
  "$TMP/main.swift" -o "$TMP/transaction-tests"
"$TMP/transaction-tests"

bash "$ROOT/Tests/run_container_path_cache_tests.sh"
python3 "$ROOT/Tests/run_container_resolution_tests.py"
