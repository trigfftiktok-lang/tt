# 版权与第三方声明

本文件用于满足 GPL-3.0 的版权、来源与许可声明要求，不是推广或致谢内容。

本项目包含或参考了以下第三方代码与技术：

- **3106 v3.2.7**, QuinnTang74 and contributors, GPL-3.0, commit `7ea02d11a13b55fa43afd744637773c9c7d07aa1`. Selected grant-chain hardening, support-build gating, Korean translations and plist/SQLite file-layer fixes adapted for 5013 3.2.16. Local adaptations retain iOS 15/AirLift, bounded redacted diagnostics and existing transactional patch protections. See `docs/UPSTREAM_3.2.7_INTEGRATION.md`.
- **3105**，作者 YangJiii，GPL-3.0。3106 基于 3105 2.0 源码修改。
- **3106**, QuinnTang74 and contributors, GPL-3.0. Filesystem-scan fallback behavior, grouped feature list, native compact tab layout and one-time entrance animation restored from [QuinnTang74/3106]([link removed]). 5013 adaptations preserve shared-file routing, iOS 15 navigation, AirLift restrictions and retained sections. Scan modifications add bounded parallel inode scanning, cancellation batching and shared discovery caching. See `docs/SCAN_INTEGRATION.md` and `docs/UI_3106_INTEGRATION.md`.
- **worse_query**，作者 Taj C（forcequitOS），GPL-3.0-or-later。iOS 26.7+/27.x 的沙箱逃逸实现。
- **GestaltX**，作者 huamidev，GPL-3.0。MobileGestalt 预设键名与机型映射交叉核对来源。
- **WCMigrate (XChatTransfer)**，作者 yangokok886，GPL-3.0。双应用文件夹迁移（替换/合并/转换）、持久化检查点续传、配置备份包与重命名审计的**设计参考**——本仓库为独立实现，未复制任何代码；迁移引擎见 `MigrationEngine.swift` 等文件。
- **YumEdit**，作者 H4CNPE，GPL-3.0。Siri AI 机型映射与区域修改护栏参考。
- **Erosion-CN**，作者 Kianuni，GPL-3.0。Erosion 简中加固版：防重启反弹规则、类型保真方法与出厂基线发现（Audio Intelligence 真机验证）。
- **WQManager**，作者 hseons，GPL-3.0。清理器安全策略与测量预算制设计参考。
- **WQ Files**，作者 kolbicz，GPL-3.0-or-later。LaunchServices 数据库直读、CSStore2 记录布局（含 iOS 26.5）与扫描诊断日志的参考实现。
- **AltGallery**，作者 bebound。软件源默认清单（AltStore 格式的动态聚合目录）；2026-11-27 对照 `57c9aef1170e13b5f1c4d4aaaeb7ef215ca1e30a` 增加截图适配与媒体 URL 校验。
- **WQ Files**，作者 Christoph Kolbicz，GPL-3.0-or-later。Caches 交换安全、授权缓存、容器标识回退等产品化实现参考；`ThreeOneOSSix/helpers/LaunchServicesStore.swift` 是 `WQLaunchServices.m` 中 LaunchServices `bdsl` CSStore 解析器的 Swift 移植（容器路径 ↔ bundle id、显示名、布局选择与边界检查）。
- **2026-11-27 selected upstream adaptations**: WQ Files commit `f89f5fb75dbc3e70726dec1c32965ee886b1b506` informs safe single-label installed-app bundle identifiers; `3ab7cec6fa77f64b190f6ea2cc146365d2edc371` informs the conservative SQLite-family preflight guard. GestaltX commit `4583b2788e6fecc056ea310b4ce76b1962be55de` informs backup metadata identity validation and local backup-path hardening. Existing GPL notices remain applicable; see `docs/UPSTREAM_REVIEW_2026-11-27.md` for reviewed revisions, local adaptations and validation limits.
- **FilzaSlop**，作者 0xjohnnydev 及贡献者。MHA-C2 应用发现与沙盒逃逸基础。
- **Pocket Poster / Nugget**，作者 LeminLimez 及贡献者，GPL-3.0。`.tendies` 壁纸格式与相关实现基础。
- **Dopamine**，作者 opa334 及贡献者。iOS 17/18 内核利用基础。
- **CrazyMind90**。FilzaSlop 沙盒逃逸基础。

- **AirCard-iOS / AirliftFFI**, Mak5er and contributors, MIT. Pinned native AirLift library and unchanged Grappa token bridge from commit `40640c4d827aeab8d798285b57d24fcf6be070d0`. License and provenance: `ThirdParty/AirLift/LICENSE` and `ThirdParty/AirLift/SOURCE.md`. Underlying AirTraffic research: [0xjohnnydev/airlift]([link removed]); paired device services: [jkcoxson/idevice]([link removed]).

本项目的原始部分按 GPL-3.0 发布。上述第三方代码仍受其各自版权与许可证约束；本项目不重新许可这些代码。

二次修改或再分发时，必须保留本文件与 `LICENSE`，并注明修改内容。
