# 3106 feature layout and motion

Source: [QuinnTang74/3106]([link removed]),
commit `ece4b421e0d1c7c01ded76baed241e9a925c4c1d`, GPL-3.0.

Restored from `FeatureHubView.swift` and compact `ContentView.swift`:

- Native inset-grouped List with uniform icon/title/detail rows replaces the
  large grid. The top status area uses the earlier 5013 identity/telemetry card.
  Device customization, apps/patches and the remaining data tools retain the
  grouped row layout. The About group, Data/tools heading and redundant App
  Data, Search and Cleaner shortcuts have been removed as requested. Backup,
  app-save backup, file replacement and migration rows remain.
- Whole-page 0.3-second ease-out entrance with 10-point vertical travel, once
  per retained feature view. Reduce Motion skips animation. Rows do not keep
  separate entrance animation state or replay effects when recycled.
- Native TabView with upstream compact symbols and system tab selection and
  navigation behavior replaces the custom dock and matched-geometry pill.
- iOS 26+ uses `tabBarMinimizeBehavior(.onScrollDown)` for the native Liquid
  Glass tab bar. Reduce Motion selects `.never`. No opaque custom tab-bar
  material or iOS-27-only appearance is synthesized. Actual appearance depends
  on the running OS/SDK and accessibility preferences.

5013 adaptations retained:

- AppNavigationView supplies iOS 15 compatibility; child screens with their
  own optional navigation wrappers receive `wrapsInNavigation: false`.
- Shared patch/configuration/backup/pairing/file destinations still route
  through the feature hub, including repeated cold/warm delivery.
- Tabs start lazily; iPad detail sections stay retained across sidebar taps.
- Scan banners live inside the selected compact tab's content safe area.
- AirLift devices keep their limited feature surface. Pairing remains
  accessible in Settings on every OS; importing does not imply JIT activation.
- Theme selection and accessibility preferences remain in place. The removed
  SpringBoard menu command is not restored from upstream.
- Settings includes a system Developer Mode guide and best-effort Settings
  deep link. It does not report or modify the system flag. iOS requires the
  user to enable it, restart and confirm; there is no local switch substituting
  for that system confirmation. iOS 15 displays that this switch is absent.

Required device checks before claiming smoother performance:

1. Scroll every Features section on iPhone/iPad, large text and landscape.
   Verify all rows and group headings remain readable and tappable.
2. Push/pop a feature repeatedly and switch every tab; the entrance must not
   replay, scans must not restart and navigation must remain intact.
3. Share a patch with the app closed, then open on another tab; check password
   presentation and the visible imported destination. Repeat for other file types.
4. Show/hide/stop a scan and open the keyboard on Files/Search. Verify the
   native tab bar and scan banner do not cover the last row or text field.
5. Verify iOS 15 navigation and AirLift restrictions separately; test Reduce
   Motion and light/dark themes. Windows syntax checks do not measure FPS or
   validate native rendering. The old dock-only fixture is not evidence for
   the restored native tab bar.
