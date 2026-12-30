# 凑狸联调 · 本机样例

独立的 iPhone 调试工具，用于 APP-14 的本机检查。先读 [验收范围](TEST_SCOPE.md)。主应用和回显扩展只接受内置样例。请用专用模拟器，分享面板中只点「凑狸样例回显」。

模拟器窗口名为「凑狸联调（本地样例）」，应用内标题为「凑狸联调」。主屏幕图标、打开链接确认框和系统分享面板的名称都为「凑狸样例回显」。在系统分享面板上请核对蓝色清单图标和这个完整名称。

## 运行

在本目录执行以下命令。需要 Xcode、XcodeGen、Python 3 和项目根目录下的 Packages。使用 Swift 6、iOS 16 及以上的调试配置。

~~~sh
xcodegen generate
open CouliLocalCheck.xcodeproj
~~~

在 Xcode 中选择 LocalCheck 和专用 iPhone 模拟器，然后运行。首页可一次运行 55 条，也可进单页检查。列表显示当前结果，点开一条可看附件、检测详情、跳转尝试或回跳判定。

| 页面 | 本机能确认的行为 | 仍需独立验证 |
| --- | --- | --- |
| 分享回显 | 四种来源标签各四组附件。验证样例标记、顺序、载荷和类型。另在详情手动打开系统面板，核对扩展接收结果 | 第三方 App 实际提供的附件、扩展可见性和来源 |
| 粘贴识别 | 五组各五条。对临时专用板调用系统模式检测，对内置原文执行本地分类。命中率只以完整观测为分母 | 通用板读取、真实粘贴权限和服务识别率 |
| 平台跳转 | 五条计划，用本机替身执行主路径、失败、过期与备用路径，事件只留在本机 | 平台 SDK、实际拉起、授权、订单归因和事件上报 |
| 链接回跳 | 九条记录。解析淘宝与自有链接的合成参数，微信只演示返回结果 | 正式域名、应用注册、回跳身份验证与令牌交换 |

四个入口为 couli-local-sample://demo/share、couli-local-sample://demo/paste、couli-local-sample://demo/jump 和 couli-local-sample://demo/callback。它们只打开页面。工具不注册正式回调，不发起业务请求，不写通用剪贴板。系统分享面板由用户主动打开，请勿选择其他接收方。

## 数据与清理

「本次记录」可保存 LocalCheck.json 与 LocalCheck.csv，按页替换上次完成的整批样例。文件放在工具的 Library/Application Support/LocalCheck 中。清理前需要确认。扩展的 LocalEcho.json 存在扩展自己的目录，请在回显页单独清除。没有共享容器。

iOS 26.5 模拟器反复在新输入上调用系统检测可能耗尽服务资源。此运行时会短暂保留未改变的内置输入，每轮重新请求检测。空闲 15 秒或自创建满 60 秒后移除。取消、清理或退到后台立即移除。其他运行时每轮移除。若同一台 26.5 模拟器反复重开检测后出现缺失，先看「系统返回」和「缺失」计数，可换用 27.3 或重启这台专用模拟器再测。未取得完整观测的批次不计入命中率。

## 复测

以下命令在新建的独立模拟器中运行。UI 用例会清理工具自己的样例记录。不要在有需要保留的样例的模拟器上运行。示例使用 iOS 27.3，也可换为已安装的 26.5。

~~~sh
python3 -B -m unittest discover -s Tests -p 'test_*.py'
xcodegen generate
device=$(xcrun simctl create 'Couli LocalCheck QA' com.apple.CoreSimulator.SimDeviceType.iPhone-17 com.apple.CoreSimulator.SimRuntime.iOS-27-3)
xcrun simctl bootstatus "$device" -b
xcodebuild test -project CouliLocalCheck.xcodeproj -scheme LocalCheck -configuration Debug \
  -destination "platform=iOS Simulator,id=$device" -parallel-testing-enabled NO
~~~

ExtraChecks 用于隔离的专项检查。损坏记录用例只在预置数据的专用模拟器运行。体验包链接用例从独立宿主验证已安装的样例，须另外核准本机模拟器名称和编号。普通工程不自动写入这些数据。Preview 目录为本机体验包脚本，需要与独立的模拟器构建和校验文件一起分发。脚本只复用自己的设备记录。正式凑狸工程不引用该目录，工具禁止非调试构建，未配置设备签名或发行权限。
