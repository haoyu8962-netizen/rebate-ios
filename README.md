# rebate-ios

凑狸 iOS 原生壳。规则见 `AGENTS.md`。

## 上手

```sh
xcodegen generate                      # 生成 Couli.xcodeproj（不入库）
open Couli.xcodeproj                   # 方案 Couli；Debug 默认连 test 环境
tools/ci/verify.sh --fast              # lint + 生成物漂移 + Debug 构建
tools/ci/verify.sh                     # 全量本机 CI（三套配置构建、测试、Release 制品扫描）
```

## 目录

| 路径 | 内容 |
| --- | --- |
| `App/` | AppShell 入口、`Info.plist`（手写、经预处理：测试深链 scheme 只在 Debug / Staging 声明）、路由接线与页面注册表（`Sources/Routing`）、Entitlements、隐私清单、`Config/*.xcconfig`；环境与地址（`Sources/Environment`）、调试源码集（`Sources/Debug`，只在 Debug / Staging 编译）、生成的 debug_only 路由表（`Sources/Generated`） |
| `Packages/Generated` | 契约生成物（`tools/codegen/gen.py` 生成，禁止手改）+ 一致性测试 |
| `Packages/Core` | Core 层：`Config`（环境类型、生效记录与切换清理）、`Router`（入口守卫、深链解析、pending_action、推送落点、启动意图排队；向量 `specs/router-vectors.json`）与各模块占位 |
| `Packages/DesignSystem` | 令牌 → SwiftUI 映射（颜色、文字样式、间距、圆角、命中区） |
| `Packages/Features` | 12 个功能 target，互不依赖 |
| `contracts/snapshot/` | 按 `contract.lock` 锁定的契约快照（`tools/contracts/sync.sh` 生成） |
| `UITests/`、`AppTests/` | XCUITest 冒烟、App 单测 |
| `tools/` | 快照同步、代码生成、本机 CI、Release 制品扫描、lint 违反样例 |

## 构建配置

| 配置 | 显示名 | 默认环境 | 调试能力 |
| --- | --- | --- | --- |
| Debug | 凑狸调试 | test | 编译 |
| Staging | 凑狸测试（构建号带 `.9` 后缀） | staging | 编译（连 prod 时只剩切换服务器） |
| Release | 凑狸 | prod（唯一） | 不编译 |

Staging 用普通命令构建即可（`xcodebuild -scheme Couli -configuration Staging build`，或 Xcode 里选 Staging）。
注意：Xcode 对自定义配置名 Staging 按本地包的 Release 编译包，包里看不到 `DEBUG`；所以调试能力一律写在
App target 的 `#if DEBUG` 里，包源码不写 DEBUG 条件（swiftlint 规则 `no_debug_condition_in_packages`，理由见 `project.yml`）。
在 Debug 或 Staging 的启动参数里加 `-CLIENT_CLOCK_OFFSET_SEC 601`，可将待办有效期与授权提示计数使用的本地时钟向前推进 601 秒。
仅 local、test 与 staging 环境生效，切换至 prod 立即恢复设备时间。重复参数和非整数会被忽略。网络请求、验证码、会话和资金时间不受影响。
`DebugClientClockTests` 分别覆盖待办的 600 与 601 秒边界、授权提示在后台停留 1799 与 1800 秒的边界。发行扫描检查调试参数未随包分发。

团队、Bundle ID、Apple ID 和构建号在 `App/Config/Base.xcconfig`，正式域名在 `App/Sources/Environment/AppEnvironment+Endpoints.swift`。
签名资料只在授权 Mac 上由 Xcode 管理。正式服务可用性与审核材料须另行核对。

## 核对发行包

用生成安装包的代码版本，在 Mac 上执行以下命令。检查工具不会签名、改写文件、上传或发送业务请求。

```sh
python3 -B -m unittest discover -s tools/launch
python3 -B tools/launch/verify_ipa.py /path/to/Couli.ipa
# 如有事先留存的校验值，加上 --sha256 和该值
```

工具在临时目录解开安装包，核对 App 标识、版本、设备架构、签名、有效期、分发类型、隐私清单、协议和 SDK。
随后运行现有的 Release 扫描，单独列出源代码中的提审阻断项。返回码 2 表示文件或安装包检查失败，1 表示包本身通过但仍有提审阻断，0 表示本地核对通过。
生产服务就绪后另跑 `python3 -B tools/launch/check.py --online`，再核对商店元数据、投放地区、账号与备案资料。仅供内部测试的构建不能用于公开提审。

## 换契约版本

改 `contract.lock` 里的提交 → `tools/contracts/sync.sh` → `python3 tools/codegen/gen.py` → `tools/ci/verify.sh`。
worktree 里仓库相对路径不成立时：`REBATE_PLATFORM_DIR=… COULI_DIR=… tools/contracts/sync.sh`。
