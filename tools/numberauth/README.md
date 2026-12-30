# APP-18 号码认证隔离验证

本工具为阿里云号码认证 iOS 2.14.20 标准静态包建立独立的 Staging 工程。仓库只包含适配源码、脚本和测试。默认工程不引用本目录的 Swift 文件，不读取认证资料。普通构建仍使用验证码。

## 可重现验证

在 iOS 仓库根目录执行。ZIP 是从[号码认证控制台](https://dypns.console.aliyun.com/sdkservice)取得的原始静态包。校验值在 prepare.py 内，文件必须保持原样。OUT 和 TEST_OUT 需要是仓库外尚不存在的目录。UDID 指向本机可用的 iPhone 模拟器。

~~~bash
python3 -B tools/numberauth/test_prepare.py
python3 -B tools/numberauth/prepare.py --logic-tests --output "$TEST_OUT"
(
  cd "$TEST_OUT" || exit 1
  xcodebuild test -scheme Couli -configuration Debug -destination "platform=iOS Simulator,id=$UDID" \
    -parallel-testing-enabled NO -only-testing:CouliTests/NumberAuthBoundaryTests \
    -only-testing:CouliTests/AliyunCarrierLoginTests -only-testing:CouliTests/CarrierLoginWiringTests \
    -only-testing:LoginTests/CarrierLoginTests
)
python3 -B tools/numberauth/prepare.py --archive "$ZIP" --output "$OUT"
for sdk in iphoneos iphonesimulator; do
  platform=iOS
  if [ "$sdk" = iphonesimulator ]; then platform='iOS Simulator'; fi
  (
    cd "$OUT" || exit 1
    xcodebuild -scheme Couli -configuration Staging -sdk "$sdk" -destination "generic/platform=$platform" \
      -derivedDataPath "$OUT/Build-$sdk" CODE_SIGNING_ALLOWED=NO ARCHS=arm64 ONLY_ACTIVE_ARCH=NO build
  ) || exit 1
  app="$OUT/Build-$sdk/Build/Products/Staging-$sdk/Couli.app"
  python3 -B tools/numberauth/check_app.py "$app" --resources "$OUT/LocalSDK/Resources" || exit 1
  tools/ci/release-scan.sh --self-test --expect TXCommonHandler --expect TXCustomModel \
    --expect NumberAuthBridge --expect NumberAuthAssembly --expect carrier-stage-resource "$app" || exit 1
done
python3 -B tools/numberauth/check_app.py "$RELEASE_APP"
~~~

逻辑测试仅使用测试替身。链接工程只做编译和包检查，生成物禁止签名。两个工程分开生成，避免单元测试启动厂商库。脚本不执行厂商 Demo。资源与隐私声明从两个切片核对后复制，保留授权页的 10 张图片及 ATAuthSDK、YTXMonitor、YTXOperators 各自的原始声明。

## 授权和数据流

- 适配器只在独立工程为 CarrierLoginRuntime 提供专用构造方法。沿用 PrivacyGate 最后的初始化步骤。没有正式契约或经批准的应用资料时工厂不产生实例。验证工程默认不装配资料来源。
- 配置在调用方通过 NumberAuthAssembly.source 提供，需匹配当前应用和已生效的协议版本。仅接受已经确认的凑狸第一方 HTTPS 文档地址。地址不得携带用户参数。严禁在源码、工程、测试、日志与截图中放实际认证参数或服务端凭据。
- 用户进入登录页后才检查取号环境。若页面已离开、同意已撤回或本轮已超时，迟到的检测结果不能接着预取。授权控件、脱敏号码、认证来源、运营商协议和原生首次未勾选状态由厂商提供。应用协议、登录帮助和邀请条由 App 负责。显示不下邀请条或页面已被占用时返回验证码页。
- 客户端只保留当前回调的结果码、布尔勾选状态或成功时的一次性令牌。授权成功仍须通过原有页面、协议版本、同意记录与会话归属检查。取消、主动改用短信和迟到回调不发登录请求。
- 只有获批后方可完成移动应用认证方案、服务端兑换、协议披露、真机验证与发布集成。账号只完成免费开通和下载，未执行取号或兑换。按 CAP-X-20 和 AC-S1-183 验证三网插卡、无卡、无蜂窝网络、弱网、超时、关闭和切换账号。另须检查系统大字、VoiceOver、协议链接、分享邀请码和取消授权页面的实际行为。模拟器和未签名设备构建不能代替这些检查。

参见[阿里云 iOS 接入说明](https://help.aliyun.com/zh/pnvs/developer-reference/the-ios-client-access)和[合规指南](https://help.aliyun.com/zh/pnvs/user-guide/number-certification-service-compliance-guidelines)。
