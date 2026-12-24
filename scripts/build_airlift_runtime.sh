#!/bin/bash
set -euo pipefail

# Make the upstream iOS-18 static library a separately loaded runtime. Never
# link it into the iOS-15 host executable or embed an unsigned loose dylib.
ROOT="${SRCROOT:?Xcode SRCROOT is required}"
case "${PLATFORM_NAME:?}" in
  iphoneos) SLICE=ios-arm64; SDK=iphoneos; TARGET=arm64-apple-ios18.0; SUPPORTED=iPhoneOS ;;
  iphonesimulator) SLICE=ios-arm64-simulator; SDK=iphonesimulator; TARGET=arm64-apple-ios18.0-simulator; SUPPORTED=iPhoneSimulator ;;
  *) echo "Unsupported AirLift runtime platform: $PLATFORM_NAME" >&2; exit 1 ;;
esac
LIBRARY="$ROOT/ThirdParty/AirLift/AirliftFFI.xcframework/$SLICE/libairlift_ffi.a"
if [[ ! -f "$LIBRARY" ]]; then
  echo "AirLift dependency missing. Run python3 scripts/fetch_airlift.py first." >&2
  exit 1
fi
OUTPUT="${BUILT_PRODUCTS_DIR:?}/AirliftRuntime.framework"
mkdir -p "$OUTPUT"
SDKROOT_PATH=$(xcrun --sdk "$SDK" --show-sdk-path)
# Static Rust archives include C++ and Apple Security/CoreFoundation clients.
xcrun --sdk "$SDK" clang -dynamiclib -target "$TARGET" -isysroot "$SDKROOT_PATH" \
  -Wl,-force_load,"$LIBRARY" -framework Foundation -framework Security \
  -framework SystemConfiguration -lc++ -lz -liconv -lresolv \
  -install_name @rpath/AirliftRuntime.framework/AirliftRuntime \
  -o "$OUTPUT/AirliftRuntime"
cat > "$OUTPUT/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>CFBundleExecutable</key><string>AirliftRuntime</string>
<key>CFBundleIdentifier</key><string>bannei.id.vn.airlift-runtime</string>
<key>CFBundleName</key><string>AirliftRuntime</string>
<key>CFBundlePackageType</key><string>FMWK</string>
<key>CFBundleVersion</key><string>1</string>
<key>CFBundleShortVersionString</key><string>1.0</string>
<key>MinimumOSVersion</key><string>18.0</string>
</dict></plist>
PLIST
/usr/libexec/PlistBuddy -c 'Add :CFBundleSupportedPlatforms array' "$OUTPUT/Info.plist"
/usr/libexec/PlistBuddy -c "Add :CFBundleSupportedPlatforms:0 string $SUPPORTED" "$OUTPUT/Info.plist"
# Verify that the binary carries the required ABI before Xcode embeds it.
SYMBOLS=$(xcrun nm -gU "$OUTPUT/AirliftRuntime")
for NAME in al_exploit_run al_exploit_write_dir al_string_free al_set_target_host; do
  if ! grep -q " _$NAME$" <<< "$SYMBOLS"; then
    echo "Missing AirLift runtime symbol: $NAME" >&2
    exit 1
  fi
done
