# APP-23 淘宝授权的 iOS 设备联调

常规工程不引入百川。内测和正式发布继续按服务端的可用方式授权。以下命令只创建独立的 Staging 工程，需 Xcode、XcodeGen、Python 3、Git 和本地交接的 iOS SDK 目录。全程不要把 SDK、图片、工程副本、授权结果或带有回跳参数的日志提交到仓库。

## 只检查 arm64 设备编译

先在仓库外准备好 ccgus/fmdb 的 2.7.12 源码仓库。SDK_DIR 指向含有原始压缩包、V6 安全图片和 MANIFEST.sha256 的本地目录。FMDB_DIR 指向含有对应提交的本地 Git 仓库。OUT 是仓库外的全新路径。

~~~sh
python3 -B -m unittest discover -s tools/baichuan
python3 -B tools/baichuan/prepare.py --sdk "$SDK_DIR" --fmdb "$FMDB_DIR" --output "$OUT"
xcodebuild -project "$OUT/Couli.xcodeproj" -scheme Couli -configuration Staging \
  -destination 'generic/platform=iOS' -derivedDataPath "$OUT/DD" CODE_SIGNING_ALLOWED=NO build
APP="$OUT/DD/Build/Products/Staging-iphoneos/Couli.app"
cmp "$APP/FMDbPrivacy.bundle/PrivacyInfo.xcprivacy" "$OUT/LocalSDK/FMDB/privacy/PrivacyInfo.xcprivacy"
tools/ci/release-scan.sh --self-test --expect AlibcTradeUltimateSDK --expect StageBaichuan \
  --expect baichuan-stage-resource "$APP"
~~~

该模式核对原始文件、只复制 Git 跟踪的源码和必要模块。它不打入 V6 图片，不登记额外回跳，不签名，运行时不创建百川端口。工程中 Objective-C 文件对 Staging 以外的编译直接报错。不要将此副本用于发布。完成自测后删除副本与独立构建产物。

- [百川 iOS 接入文档](https://baichuan.taobao.com/docs/doc.htm?treeId=129&articleId=118593&docType=1) 对应交接的 AlibcTradeUltimateSDK 5.0.0.18。两个交易静态库引用 TKCpsManage 和 munion，因此需要 MunionBcAdSDK。压缩包有两份相同的库，只用交易组件随附的一份。宿主不使用广告接口、广告标识或 ATT，不为 SDK 放开 ATS。
- [FMDB 2.7.12](https://github.com/ccgus/fmdb/releases/tag/2.7.12) 取固定提交。Xcode 会漏打位于包目标目录外的资源，故额外随包附上原始隐私清单和许可。Apple [第三方 SDK 要求](https://developer.apple.com/support/third-party-SDK-requirements/) 和厂商个人信息处理情况仍需逐项核对。静态链接成功不能证明隐私合规。
- SDK 调试日志关闭。客户端回跳由本地 V6 资料及契约共同确定。联盟授权入参仅用服务端本次下发的 sdk_app_key，两者不得互相替代。符合 scheme 的返回永不传给普通深链。SDK 只在已同意且网络可用时启动，取消、超时、撤回或更换会话后不接收旧授权结果。

## 设备联调条件

APP-23 的 iOS 登记经契约仓库合并后，用标准同步流程更新 contract.lock 和快照。不能手改快照、手填 Info.plist 或复用其他端的回跳。脚本会在复制资料前检查锁定摘要、回调和三个查询项。核对百川账号准入、V6 图片、SDK 告知、授权图标、服务端开关及 CAP-TB-05 (f) 范围后，使用另一个全新目录在 prepare.py 命令后加 --device，打开隔离工程，选择 Staging 配置与获准测试的设备。

验证拒绝隐私和断网不启动，联网后初始化一次。用测试号覆盖已安装、未安装、用户取消、回跳、超时、撤回、断网和账号切换。只记录脱敏的成功与失败分类。核对服务器返回账号绑定结果及 web_code 降级路径。商品唤起和归因需另按 CAP-TB-11 验收。未满足上述条件时只能记录设备架构构建结果。
