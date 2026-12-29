# AGENTS.md（rebate-ios）

凑狸 iOS 原生壳。与负责人沟通一律用中文、大白话；他只拍业务决定、提供素材与账号。

## 1. 依据在哪里

| 要查什么 | 看哪里 |
| --- | --- |
| 三端分层、Core、WebView 与桥、设计系统 | 规划仓库 `../couli` 的 `规划/03_前端架构.md`（读远端主干：`git -C ../couli show origin/main:<路径>`） |
| 任务清单与验收 | `规划/05` §3.6（APP-01…16） |
| 业务规则取值（BR） | `规划/08_业务规则/`；不在本仓库复述数值 |
| 接口、错误码、枚举、桥、路由、文案 | `contracts/snapshot/`（从 `../rebate-platform/contracts/` 按 `contract.lock` 锁定的提交转写，禁止手改） |
| 设计令牌 | `contracts/snapshot/design/design-tokens.json`（从规划仓库 `design/tokens/design-tokens.json` 按 `contract.lock` 转写） |
| 设计稿（不公开，不提交到任何仓库） | 先读 `../couli-runs/先读我.md`。以 `../couli-runs/design-ui-r3/` 为准；`../couli-runs/design-hifi/` 是旧稿，只在新稿没画到时参考。两处都没画到就问负责人，不猜界面 |
| 界面规则（改任何界面前先读；设计稿只管信息结构，控件外形用系统的） | 规划仓库 `../couli` 的 `design/ui-rules/README.md` 与 `design/ui-rules/ios.md`（读远端主干，同上） |
| 已知的坑、排障结论、本机测试的假失败 | `docs/dev-notes.md`（只记结论；过程写在 PR） |

## 2. 命令

| 用途 | 命令 |
| --- | --- |
| 生成工程 | `xcodegen generate` |
| 契约快照（换锁定版本时） | `tools/contracts/sync.sh` |
| 生成代码 | `python3 tools/codegen/gen.py`；`--check` 只查漂移 |
| 本机 CI | `tools/ci/verify.sh`（lint + 生成物漂移 + 构建 + 单测 + Release 制品扫描）；`--fast` 只到 Debug 构建 |
| Staging 构建 | `xcodebuild -scheme Couli -configuration Staging build`（不需要额外参数） |

## 3. 硬规则

1. 依赖方向：App → Features → Core → Generated；Feature 之间不互相依赖，跨功能跳转只经 Router（路由名）。
2. `Packages/Generated/` 与 `contracts/snapshot/` 是生成物，不手改；改生成器或换锁定版本后重新生成。
3. 金额是整数分（`Int64`），不用浮点；格式化只走 DesignSystem 的格式化函数。
4. 业务页面不硬编码中文文案，文案经文案字典取键（BR-TEXT-12）。
5. 第三方 SDK 只在 `PrivacyGate.onConsented()` 里初始化。
6. 调试能力（环境切换、诊断面板、一致性测试页、HomePreview 等）只在 Debug / Staging 编译，Release 制品里不存在。写在 App target 的 `#if DEBUG` 里（App target 在 Debug、Staging 都定义 DEBUG）；本地包在 Staging 下按 Release 编译、看不到 DEBUG，包源码不写 DEBUG 条件（Generated 的 debug_only 路由除外，App 侧另有生成的 `DebugOnlyRoutes`）。
7. 密钥、证书、签名资料不入库；没给的 Bundle ID / Team / AppKey 用占位并登记 `../couli-runs/NATIVE/needs.md`。
8. 同一工作树同时只有一个写入者。直接受指派的主会话负责自己的分支。委派的实现子代理不提交、不装依赖。
9. Swift 6 语言模式（严格并发）；最低 iOS 16；状态用 `ObservableObject` + `@StateObject`，不用 `@Observable`；导航用 `NavigationStack`。

## 4. 一次改动怎么交付

按规划/11 §7.3 第 27、29 项执行。直接受负责人指派的主会话可在自己的分支提交、推送和开 PR。独立改动准备好就送检，合并前核对实际依赖、冲突和必过检查。同一功能用一张 PR，随单记录验收和完成状态。已有任务沿用原分支，不重开登记单。不要直接写主干，也不要覆盖其他会话的改动。

- 普通颜色、间距、排版和非敏感文案由同一会话修改、自检。验证受影响状态，实际打开模拟器或设备看改动，结果写入 PR。无需单独派人先写失败测试、写空骨架或手填资金证据。
- 普通功能由一个会话完成实现和配套测试，跑相关模块和设备验证，做一次独立评审。只有阻断问题需要针对性复核。按可见行为和交互验收，避免把普通样式和文案写成整段固定值。
- 金额、分佣、订单归属、身份、授权、隐私、合规承诺、系统桥、签名与发布保持严格流程。按实际行为判定，混合改动和不明范围从严。保留独立写测、先失败后通过、独立评审和受影响链路全量验收。不得自行削弱既有测试、密钥扫描、必过检查或生产条件。
