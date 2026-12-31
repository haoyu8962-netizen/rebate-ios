---
name: run-rebate-ios
description: Build, install, launch, drive and screenshot the rebate-ios (凑狸 iOS) Debug app on an iOS Simulator with the built-in fake backend; open pages by deep link, start logged in, run one UI test class. Use when asked to run / start / launch / screenshot / 看看 / 跑起来 the iOS app or to confirm a change works in the real app (not just unit tests).
---

# 运行 rebate-ios（模拟器 + 本机假服务）

Debug 包带一个本机假服务（`-CouliFakeLoginServer`，URLProtocol 桩，不连任何地址）。用驱动脚本编译、装包、启动、开深链、截图，
不需要后端，也不需要开发者账号。下文路径都相对仓库根目录。

驱动：`.claude/skills/run-rebate-ios/driver.sh`（zsh）。

## 前提

- macOS + Xcode（本说明在 Xcode 27.3 / iOS 26.5 模拟器上实测），`brew install xcodegen`。
- 第一次编译要能访问 GitHub（解析 swift-snapshot-testing 等测试依赖）。离线时把已下载好的 `SourcePackages` 目录交给
  `COULI_SPM_DIR`。
- 选一台自己的模拟器：`xcrun simctl list devices available`，把 UDID 设成 `COULI_SIM`。
  本机常有别的会话同时用模拟器，**不要用 `booted`**，也不要动别人正在用的那台。

## 跑起来（代理用这条路）

```bash
export COULI_SIM=<你的模拟器 UDID>
D=.claude/skills/run-rebate-ios/driver.sh
$D build                       # xcodegen + Debug 模拟器包，产物 .build/run-skill/…/Couli.app（首次约 1.5 分钟，增量十几秒）
$D boot && $D install
$D launch                      # 游客，已同意隐私，假服务
$D shot                        # 截图，打印文件路径（默认 .build/run-skill-shots/<时分秒>.png）
$D open Search 'q=paper&platform=jd'   # 深链：couli-debug://r/<路由>?<参数>
$D shot .build/run-skill-shots/search.png
$D launch login -CouliStartTab orders  # 假账号已登录，冷启动停在订单 Tab
$D log 2m 60                   # 本 App 最近 2 分钟日志的最后 60 行
$D stop
```

截图后用 Read 打开 PNG 亲眼看，空白页或报错页不算跑通。

### 启动参数（`launch` 后面追加）

| 参数 | 作用 |
| --- | --- |
| `login`（驱动的模式词，放第一个） | 加 `-CouliFakeTradeLoggedIn`：冷启动即已登录的假账号，订单、钱包有样例数据 |
| `-CouliStartTab orders` / `me` | 冷启动停在订单 / 我的（首页是默认，不接受 `home`） |
| `-CouliFakeSearchAllOff` | 三个平台搜索都关 |
| `-CouliCatalogPage Gallery` | 直接打开组件目录页（调试用） |
| `-CouliDebugLayoutWidth 320` | 按 320 宽排版 |

驱动固定带 `-CouliPrivacyPreset consented -CouliFakeLoginServer -CouliUpdateReset 1 -CouliHideDebugInfo 1`，与
`UITests/LoginSmokeTests.swift` 一致。其余开关在 `App/Sources/Debug/` 里搜 `-CouliFake`。

### 能用深链打开的页面

路由与参数以 `contracts/snapshot/contracts/routes.json` 里 `entry` 含 `deeplink` 的条目为准，例如：
`Search`（`q`、`platform`）、`HotRankList`、`ProductDetail`（必填 `platform`、`product_key`）、`Help`、`Rules`、`Agreement`。
`OrderList`、`OrderDetail`、`Me`、`Wallet` 只允许站内和推送进入，深链会被拦下、App 停在原来那页；订单和我的用 `-CouliStartTab` 进，其余用界面测试点进去。

假搜索按关键词出不同状态（见 `App/Sources/Debug/DebugFakeSearch.swift`）：普通词出两页样例商品，含 `fail` 出错误页（实测），
`busy` 限流、`none` 空结果、`slow` 慢 3 秒、`states` 各种商品状态（按代码，未逐个截图）。

### 要点按钮、填表单时

`simctl` 不能点屏幕。两条路：
- 跑现成的界面测试类：`$D uitest DeepLinkSmokeTests`，或 `$D uitest LoginSmokeTests/<方法名>`。这会自己编译测试包，
  首次几分钟。输出通过 / 失败的用例名，完整日志在 `.build/run-skill/logs/uitest.log`。
- 会话里有 iOS Simulator 控制工具时，用它点按、截图（App 已由本驱动装好、启动）。

## 人工路径

`xcodegen generate` → `open Couli.xcodeproj` → 方案 Couli、选模拟器、Run。这样跑的是连 test 环境的真实后端，不带假服务参数；
要假数据，在 Scheme 的 Arguments 里加上面那组参数。

## 坑

- **截出来的是当前检出的代码。** `build` 编译驱动所在的这份检出；在 `main` 上截的就是主干界面，没合并的 PR 看不到。
  要看某个 PR 的界面，先切到那个分支再 `build`。已经有那个分支编好的 Debug 模拟器包（临时签名）时，可以设
  `COULI_DERIVED=<它的派生目录>` 直接 `install`，不用重编。
- **必须临时签名**（`CODE_SIGN_IDENTITY=-`），不能用 `CODE_SIGNING_ALLOWED=NO`。不签名的包在模拟器上写不进钥匙串：
  `login` 不生效（订单 Tab 弹登录页、我的显示「还没有登录」），游客搜索出「出了点问题，请稍后再试」，首页只剩搜索框和粘贴卡。
- `Help`、`Rules`、`Agreement` 这类页面是 H5，没有后端时显示「页面打不开，请检查网络后重试」，这是预期，不是 App 坏了。
- 每次 `launch` 都会先结束旧进程再冷启动；假服务冷启动会清掉会话和订单页筛选记录（要保留筛选加
  `-CouliFakeOrdersKeepState`）。
- `shot` 默认等 2 秒再截；冷启动直达订单 / 我的时用 `COULI_SHOT_DELAY=4`，否则可能截到还没出数据的页面。
- `boot` 和 `uitest` 必须给 `COULI_SIM`；只有其余命令在没设时退回 `booted`。
- `xcodebuild` 对自定义配置名 Staging 按 Release 编本地包，调试开关在 Staging 包里只剩切换服务器；本驱动只编 Debug。

## 排错

| 现象 | 处理 |
| --- | --- |
| 登录态不生效、搜索出错误页 | 包没有签名：重新 `$D build`（驱动已带临时签名），再 `install` |
| `没有 …Couli.app，先运行 build` | 先 `$D build`；看 `.build/run-skill/logs/build.log` |
| `xcodegen` 失败 | 看 `.build/run-skill/logs/xcodegen.log`；确认已装 xcodegen |
| 深链开了还停在首页 | 路由不允许深链或缺必填参数，查 `routes.json` |
