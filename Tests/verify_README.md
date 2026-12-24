# 运行时验证脚本（macOS 宿主运行）

## filereplace 全流程（28 项）

```bash
cd /tmp && cp "$(pwd)/../Tests/verify_filereplace_main.swift.txt" /tmp/main.swift 2>/dev/null || true
# 从仓库根执行：
swiftc -O Tests/verify_filereplace_main.swift.txt \
  ThreeOneOSSix/helpers/FileReplaceService.swift \
  ThreeOneOSSix/helpers/ActivityHistory.swift \
  -o /tmp/filereplace-verify && /tmp/filereplace-verify
```
覆盖：替换+备份字节完整性、二次替换备份隔离、记录持久化、恢复+aside、
aside 清理上限、删除强制备份、删除后恢复（时序敏感）、受保护路径护栏 4 条、
预设增删改查去重持久化自清理。脚本自清理，不污染真实 ~/Documents。

## 更新检查端到端（发布后，访问公开 release hosting API）

```bash
(
  set -e
  TMP=$(mktemp -d)
  trap 'rm -rf "$TMP"' EXIT
  cp Tests/verify_update_e2e.swift.txt "$TMP/main.swift"
  swiftc -O -parse-as-library -swift-version 5 \
    ThreeOneOSSix/helpers/AppUpdateChecker.swift "$TMP/main.swift" \
    -o "$TMP/update-e2e"
  EXPECTED_RELEASE_VERSION="${EXPECTED_RELEASE_VERSION:-3.2.18}" "$TMP/update-e2e"
)
```
在目标版本发布到 `quangbaong/app5013` 后执行；可用环境变量
`EXPECTED_RELEASE_VERSION` 指定后续版本。验证未认证的 latest 请求、公开发布页、
稳定版本标记、IPA 与 `SHA256SUMS.txt` 附件，以及生产代码的版本比较和完整检查结果。
同版本不提示更新，3.2.17 安装可识别新版本。这里直接编译生产 `AppUpdateChecker`，
不再复制版本比较实现，也不把历史 v3.2.1 写死为当前最新版本。

## 历史结果（2026-11-12，不代表当前公开发布验证）
- FileReplace 全流程：PASS 28/28（双跑，自清理验证无残留）
- 更新检查 e2e：PASS 7/7
- CLI 策略链：PASS 146/146（含 23 项 v3.2.1 发布门断言）
- 二进制层：12 新模块符号/常量在最终 IPA 内确认；三语 .strings 新 key
  在 IPA 内确认（plutil -extract 的点号路径会误报，需转 XML 直查）
- 仅真机可验：红字横幅视觉、四要素体检的真机实时列、Siri AI 写入效果

## Text editing, backup identity and file-family regressions

Run from the repository root on macOS with the Xcode Swift toolchain:

```bash
python3 Tests/run_text_file_tests.py
python3 Tests/run_backup_identity_tests.py
python3 Tests/run_sqlite_family_tests.py
```

- The text suite compiles the production text service with grant/write adapters.
  It covers encoding, BOM and newline preservation, bounded reads, file types,
  save conflicts and container boundaries; it does not test the backup engine.
- The backup suite compiles the production backup center. It covers record and
  payload identity, unsafe paths, journal target/feature matching, and preserving
  unfinished journals' recovery versions across retention cleanup.
- The SQLite-family suite uses the production file service with real SQLite/WAL
  files and backup adapters. It checks individual-file mutation refusal,
  mandatory snapshots before safe deletion, whole-folder copies and preserving
  the destination when a move fallback fails.

These commands fail explicitly when the required native toolchain is missing;
that outcome is not a test pass. The macOS CI workflow runs all three suites.
The text editor's disappearance/reappearance during an initial load also needs
a native UI check: returning to a retained editor must restart the canceled load.
