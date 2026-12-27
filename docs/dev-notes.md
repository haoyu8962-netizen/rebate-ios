# 实现笔记

给后来改代码的人看的坑和排障结论，每条只写现象、原因、做法、没验证的。过程和测试数据在对应 PR，规则在规划仓库，都不在这里重复。条目作废就删掉。

本仓库公开：不写密钥、内部地址、个人路径和还没修的资金缺陷。

## 自写底部半屏

### 滑入时正文先到位、面板后到（2026-12-23，已修，iOS 17 起）

- **现象**：首页「查返利」打开时，正文第一帧就画在最终位置，标题和底板随后才滑上来。
- **原因**：两个条件同时成立才出现——正文放在 `ScrollingBody` 的 `ViewThatFits` 里，半屏又挂在导航栈外（`RootView`）。挂在页面内的半屏正常。这是逐项开关对比出来的；SwiftUI 内部为什么这样，没有官方说明。
- **做法**：`ModalOverlayModifier` 对底部半屏加 `movesAsOnePiece`（`geometryGroup()`）。新写的半屏走 `couliSheet` 就自带，不用另加。
- **守卫**：`AppTests/SheetMotionTests` 逐帧量面板上沿到正文上沿的距离。
- **没验证**：iOS 16 没有这个系统能力，维持原样，也没有环境确认它有没有这个问题。`transformEffect(.identity)` 能不能代替，只在 iOS 27.3 上看过有效，没有采用。

### 关闭时没有退出动画（未修）

- **现象**：`couliSheet`、`couliPanel` 关闭时瞬间消失，遮罩也不淡出；代码里写了 0.2 秒动画，实际没有播放。`couliDialog` 走同一段代码，应当一样，没单独测。
- **原因**：没查。改它会牵动全部弹层。
- **去向**：`DS-02-iOS-3` 把弹层换成系统容器时一并验收。换完后，本节两条都可以删。

## 本机跑测试

- 首页截图的基准是 Display P3 PNG。渲染位图直接交给关闭了色彩管理的比对器，可能报出约 23% 的差异。现在预期图和实际图都先经 PNG 解码，保留原基准、像素检查和精度。2026-12-26 在 iPhone 17 / iOS 26.5 连续三轮通过，每轮 11 张。
- 提现再次提交会先清空旧错误。`FuIosPayout50301Tests` 已等到下一次非空错误出现且编号不同再断言（`759224c`）。
- `PlatformIconResourceTests` 逐一核对文件的父目录和文件名。`/tmp` 是 `/private/tmp` 的别名，比较父目录前要先解析路径，不能按原路径长度截字符串。
- 钱包、收款、提现和记录的大字基准在 iOS 26.5 受第一个原生返回箭头的字号影响。先跑默认字号再切到辅助字号与冷启动直接跑辅助字号，标题栏中只有箭头所在的 41 × 70 物理像素范围有明显差异。测试宿主第一次展示时先以默认字号建立同一套系统导航，之后再按画布设置字号。分别单跑和先跑金额换行再跑整组都通过。标题带 54…100 点及千分之二的差异上限不变，继续使用 XCTest 录图。系统半屏几何另受机型安全区影响，基准用 iPhone 17 / iOS 26.5 复验。
- 实名授权的系统半屏也按 iPhone 17 / iOS 26.5 录制。固定测试画布宽和高仍会继承机型底部安全区。17 Pro Max 与 17 的默认、大字两张图仅底部区域不同。普通 iPhone 17 上独立录制的两张 PNG 与两轮完整流程的实际产物逐字节一致。保留深色图、原精度和头部区域检查。

## 桥一致性页有标题但没有测试按钮

页面入口在 /conformance/，Vite 可能把脚本写成从 /assets/ 加载。只发布入口目录会让首轮等待超时。使用 contract.lock 对应的 rebate-platform，在已有依赖的 apps/h5 目录执行 `APP_ENV=local pnpm exec vite build --mode conformance`。用项目脚本在 iOS 仓库运行，H5 指向刚才的 apps/h5，UDID 为专用模拟器。脚本只在子进程执行期间提供本机静态资源，入口引用不完整时提前报错。

    python3 tools/testing/bridge-conformance.py "$H5/dist/web/conformance" -- \
      xcodebuild test -scheme Couli -configuration Debug -destination "platform=iOS Simulator,id=$UDID" \
      -parallel-testing-enabled NO -only-testing:CouliUITests/BridgeConformanceCompletenessTests \
      -only-testing:CouliUITests/BridgeConformanceUITests \
      -only-testing:CouliUITests/BridgeConformanceBatches \
      -only-testing:CouliTests/DebugConformancePageTests -only-testing:CouliTests/DebugConformanceTransportTests

测试页处于导航栈底，没有业务页面归属。默认检查真实服务对无归属调用的拒绝。仅用模拟器内存端口另测有效参数、分派次数与正常返回。模拟断网时先经本机服务完成设备注册，再对指定请求返回传输失败，避免签名请求被未注册设备提前拒绝。专用模拟器测试可能写入测试剪贴板与申请系统权限。不能由这组结果推断正式服务可用、相册实际写入或第三方跳转成功。

命名批次分别检查未登录、超时取消、权限与分享、以普通网页打开和两种容器。日志的 COULI_H5 行保留网页原判，match=false 不能算网页通过。当前锁定页面未提供「保存图片」四种权限与错误分支及「打开客服」超时的用户点按，宿主先回 90404。关闭容器前的保存同样未触发，不能据此断言测过挂起中关闭。外跳目标全部为 trade_only，超时分支先回 90403。上述拒绝必须在业务端口调用前发生，更新网页与契约时重新核对判断。
