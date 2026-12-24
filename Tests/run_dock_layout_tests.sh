#!/bin/bash
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
TMP="$(mktemp -d)"
OUTPUT="${DOCK_TEST_OUTPUT:-$TMP/results}"
mkdir -p "$OUTPUT"
DEVICE=""
run_bounded() {
  python3 "$ROOT/Tests/run_with_timeout.py" "$@"
}
cleanup_device() {
  if [[ -n "$DEVICE" ]]; then
    run_bounded 10 xcrun simctl shutdown "$DEVICE" >/dev/null 2>&1 || true
    run_bounded 10 xcrun simctl delete "$DEVICE" >/dev/null 2>&1 || true
    DEVICE=""
  fi
}
cleanup() {
  local status=$?
  if [[ "$status" -ne 0 && -n "$DEVICE" ]]; then
    echo "Collecting Simulator state before cleanup"
    run_bounded 15 xcrun simctl list devices -j > "$OUTPUT/failure-devices.json" 2> "$OUTPUT/failure-devices.stderr" || true
    run_bounded 15 xcrun simctl spawn "$DEVICE" launchctl list > "$OUTPUT/failure-processes.log" 2>&1 || true
    run_bounded 20 xcrun simctl spawn "$DEVICE" log show --last 2m --style compact \
      --predicate 'process == "DockLayoutTests"' > "$OUTPUT/failure-app.log" 2>&1 || true
  fi
  cleanup_device
  rm -rf "$TMP"
}
trap cleanup EXIT

# Hosted runners can hang in a separate simctl boot call before bootstatus
# ever runs. Let bootstatus initiate boot and bound every service interaction.
# Try a second installed iOS runtime only when startup fails; test failures
# themselves are never retried or ignored.
echo "Discovering available iOS simulator runtimes"
run_bounded 120 xcrun simctl list runtimes available -j > "$TMP/runtimes.json"
python3 - "$TMP/runtimes.json" > "$TMP/runtime-ids.txt" <<'PY'
import json,sys
r=[item for item in json.load(open(sys.argv[1]))["runtimes"]
   if item.get("isAvailable") and item["identifier"].startswith("com.apple.CoreSimulator.SimRuntime.iOS-")
   and int(item["version"].split(".")[0]) >= 18]
if not r: raise SystemExit("No available iOS 18+ simulator runtime")
r.sort(key=lambda item:tuple(int(n) for n in item["version"].split(".")),reverse=True)
preferred=[item for item in r if item["version"].startswith("26.0")]
ordered=preferred+[item for item in r if item not in preferred]
for item in ordered[:2]: print(item["identifier"])
PY
BOOTED=0
while IFS= read -r RUNTIME; do
  echo "Creating dock test simulator for $RUNTIME"
  if ! DEVICE=$(run_bounded 45 xcrun simctl create "5013 dock layout" com.apple.CoreSimulator.SimDeviceType.iPhone-16-Pro-Max "$RUNTIME"); then
    continue
  fi
  echo "Booting and monitoring dock test simulator $DEVICE"
  if run_bounded 150 xcrun simctl bootstatus "$DEVICE" -b; then
    BOOTED=1
    break
  fi
  echo "Simulator startup failed for $RUNTIME; collecting state before trying the next runtime"
  run_bounded 15 xcrun simctl list devices -j > "$OUTPUT/startup-devices.json" || true
  cleanup_device
done < "$TMP/runtime-ids.txt"
if [[ "$BOOTED" != 1 ]]; then
  echo "FAIL: no simulator completed startup within the timeout" >&2
  exit 1
fi

APP="$TMP/DockLayoutTests.app"
mkdir -p "$APP"
SDK=$(xcrun --sdk iphonesimulator --show-sdk-path)
ARCH=$(uname -m)
echo "Compiling dock layout fixture"
xcrun swiftc -parse-as-library -swift-version 5 -sdk "$SDK" -target "$ARCH-apple-ios18.0-simulator" \
  "$ROOT/ThreeOneOSSix/views/AppDockLayout.swift" \
  "$ROOT/Tests/verify_dock_layout.swift" -o "$APP/DockLayoutTests"
cat > "$APP/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>CFBundleExecutable</key><string>DockLayoutTests</string>
<key>CFBundleIdentifier</key><string>bannei.id.vn.dock-layout-tests</string>
<key>CFBundleName</key><string>DockLayoutTests</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>CFBundleVersion</key><string>1</string>
<key>CFBundleShortVersionString</key><string>1.0</string>
<key>MinimumOSVersion</key><string>18.0</string>
<key>UILaunchScreen</key><dict/>
</dict></plist>
PLIST
codesign --force --sign - "$APP"
echo "Installing and running dock layout fixture"
run_bounded 60 xcrun simctl install "$DEVICE" "$APP"
# Installation creates the data container. Resolve it before launch: simctl
# can stall waiting for a launch acknowledgment while the app writes results.
DATA=$(run_bounded 20 xcrun simctl get_app_container "$DEVICE" bannei.id.vn.dock-layout-tests data)
python3 "$ROOT/Tests/run_dock_fixture.py" --device "$DEVICE" \
  --data-container "$DATA" --output "$OUTPUT" --timeout 120
run_bounded 20 xcrun simctl io "$DEVICE" screenshot "$OUTPUT/dock-layout.png"
