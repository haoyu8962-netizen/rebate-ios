# 凑狸 iOS 推送联调

当前默认工程继续使用 NoPushTokenSource。独立的 Staging 工程只验证编译、链接和打包资源，不签名、不运行厂商代码。普通 Debug 的测试工程没有厂商库。仓库中没有 SDK 原包、AppKey、AppSecret、推送证书和 APNs 权限。

## 可复现检查

从 rebate-ios 仓库根目录执行。ARCHIVES 是本机已核对的「原厂文件」目录，DEVICE 是单独使用的 iOS 26.5 模拟器标识。不要在公共构建机存放签名或服务端凭据。

~~~bash
set -euo pipefail
python3 -B tools/mobpush/test_prepare.py
root="$(mktemp -d)"
logic="$root/Logic"
link="$root/Linked"
python3 -B tools/mobpush/prepare.py --logic-tests --output "$logic"
(
  cd "$logic"
  xcodebuild test -project Couli.xcodeproj -scheme Couli -configuration Debug \
    -destination "platform=iOS Simulator,id=$DEVICE" -parallel-testing-enabled NO \
    -derivedDataPath "$root/TestData" -test-iterations 2 \
    -only-testing:CouliTests/MobPushSourceTests -only-testing:CouliTests/MePushTests \
    -only-testing:CouliTests/PushOpenTests -only-testing:CouliTests/PermissionAlertsTests \
    -only-testing:CouliTests/SharePhotoWriterTests
)
python3 -B tools/mobpush/prepare.py --archives "$ARCHIVES" --output "$link"
for sdk in iphoneos iphonesimulator; do
  platform=iOS
  if [[ "$sdk" == iphonesimulator ]]; then platform="iOS Simulator"; fi
  (
    cd "$link"
    xcodebuild -project Couli.xcodeproj -scheme Couli -configuration Staging -sdk "$sdk" \
      -destination "generic/platform=$platform" -derivedDataPath "$root/$sdk" \
      CODE_SIGNING_ALLOWED=NO build
  )
  app="$root/$sdk/Build/Products/Staging-$sdk/Couli.app"
  python3 -B tools/mobpush/check_app.py "$app" --resources "$link/LocalSDK/Resources"
  bash tools/ci/release-scan.sh --self-test --expect StagedPushSource \
    --expect MinimalPushPrivacy --expect mobpush-stage-resource "$app"
done
~~~

对解包后的正式应用单独运行以下检查。不要传入联调资源。

~~~bash
python3 -B tools/mobpush/check_app.py "$RELEASE_APP"
bash tools/ci/release-scan.sh "$RELEASE_APP"
~~~

## 连接与撤回

- 采用 MobPush 4.5.2、MOBFoundation 20260828 和 FlyVerifyCSDK 1.0.37。脚本按三个压缩包各自的 SHA-256 验证，只复制主库、资源和隐私清单，不接通知扩展。设备和模拟器都须有对应的声明。
- 由 PrivacyGate.onConsented 的推送步骤启动，未同意、基本模式、清理未完和需要再次确认时都不启动。仅在系统已正式授权通知、当前 Bundle ID 与获准的沙盒配置一致时使用。配置入口默认返回空值。独立代码不会主动弹系统授权框。
- 先向厂商回传同意结果，收到成功回调后再查系统权限、隐私状态和请求编号。超时或失败后中止这一轮，下次前台检查才重试。关闭自动转发和厂商页面跳转。通知只按原 AppNotificationDelegate 校验过的 message_id 去服务端回查，不读取推送里给出的跳转地址。
- APNs 令牌只交给厂商。业务接口沿用 PushTokenReporter，只收到 provider 为 mobpush 的注册号，长度上限为 4096。注册号保存在进程内，登录、切号和退出仍由原会话策略控制。撤回、换环境或发现系统通知权限关闭即丢弃注册号，旧回调失效。解除旧设备与账号的关联还需要服务端配合。
- 适配器中的厂商隐私代理关闭了本版暴露的位置、无线网络、广告标识、厂商标识、IP、社交、运营商和屏幕信息等可选项。MOBFoundation 和 FlyVerifyCSDK 的原始声明仍列出设备标识、崩溃和性能数据。编译、声明和选择器检查不能证明真机数据行为。
- 真机接入前须确认 MobTech 应用归属、设备推送能力、APNs 环境、服务端可用通道、厂商可选采集策略、撤回后数据处理方式、协议与商店隐私回答。应分别验证关通知、开通知、撤回、退出、切号、离线、冷启动、角标、重复消息和过期消息。保留系统原有的通知委托和应用内查看方式。

依据为[厂商 iOS 集成文档](https://m.mob.com/wiki/detailed?id=136&wiki=502)、[Apple 的 APNs 注册说明](https://developer.apple.com/documentation/usernotifications/registering-your-app-with-apns)及各自版本的公开头文件。厂商头文件存在已弃用接口、空值标注及模块头警告，须跟踪厂商更新。
