#!/bin/bash
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT
cp "$ROOT/Tests/verify_container_path_cache_main.swift.txt" "$TMP/main.swift"
swiftc -O -swift-version 5 \
  "$ROOT/ThreeOneOSSix/helpers/ContainerIdentityResolver.swift" \
  "$TMP/main.swift" -o "$TMP/container-cache-tests"
"$TMP/container-cache-tests"
