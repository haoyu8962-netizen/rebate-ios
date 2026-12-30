# 首页图片和弹窗动效

对应 APP-11、F-HOME-08、DSX-64 和 BR-TEXT-26。实现文件在 HomeCore、Home、DesignSystem/Images 和宿主的 App/Sources/Images。业务规则以规划仓库为准。

## 版本和接入范围

- [Airbnb Lottie 4.6.1](https://github.com/airbnb/lottie-ios/releases/tag/4.6.1) 已接入。只有 Home 及其测试目标依赖播放器。[官方 Swift 包](https://github.com/airbnb/lottie-spm/blob/4.6.1/Package.swift) 的 iOS 下限为 13，覆盖本项目的 iOS 16。制品的 SHA-256 为 `03d3f3b085da9479bcab7b0ad4b6d75a88425d27bf3c7582698fddce14c9181f`。许可证随 App 资源提供。
- 基本模式不请求、不展示弹窗。正常首页仅在已同意后由宿主装配相应的下载器。没有全局启动调用。播放器只读取本地校验的动画模型和内嵌图像，不使用播放器的 URL 下载器、文件读取和共享图片缓存。需要停用时可在运营配置中撤下动效字段，静态弹窗仍可展示。
- SDK 核对建议为登记依赖和用途。框架随附的隐私清单声明无采集项、无跟踪、无跟踪域名，文件时间戳理由为 C617.1。没有新增设备权限、广告标识、用户账户传递或对播放器提供方的网络请求。App 仍需从自己的素材域名取图，提审前应由负责人核对第三方清单、协议版本及平台登记要求。没有改动用户提供的送审稿。

## 每次展示

- 静态图和动效并行准备。静态图直接随展示对象持有，关闭、换页或到期后解除持有。静态图加载失败时不展示、不计次。基础图片缓存由设置清理、环境切换和隐私清理共同管理。已取消的旧请求不会交给新会话。
- 动效地址暂按静态图同一 HTTPS 来源校验，文件名与摘要一致。无凭据、无 Cookie、无跳转，流式限制下载大小。校验文件长度、摘要、时长、画布、依赖和解码结果。内嵌图片按缩图的实际行宽计费。缺图、循环嵌套、音轨、下载超时和校验失败都回退到静态图。
- 每次打开只取一次 [系统的减弱动态效果设置](https://developer.apple.com/documentation/uikit/uiaccessibility/isreducemotionenabled) 和动效就绪状态。迟到的文件不影响本次展示。按兜底图比例缩放，动画居中。关闭、点图、退出时立即停止，关闭控件和推广标识不依赖动画播放进度。
- 当前工程预算为图片解码缓存 32 MiB、最多 128 项，响应缓存内存 4 MiB、磁盘 80 MiB。只保留最近一份就绪的动画。内嵌图解码预算 8 MiB，展开图层最多 2048 层，预合成嵌套最多 32 级。超出预算仍展示静态图。这些是客户端的保护设置，上线前用运营素材和低内存真机复测。

## 回归入口

- HomeCoreTests 的 HomePopupAnimationTests、HomeGoldenPagesTests、HomePopupTests 检查真实契约、点击、门槛和计次。HomeTests 的 HomePopupMotionTests 核对校验、缓存、播放和停止。
- HomePopupMotionSnapshotTests 在固定局部画布比较首帧和静态图。图层截图使用逐帧绘制引擎，取同一测试素材中时间零的位移值。HomePopupMotionUITests 运行真实首页和默认播放引擎，验证系统合成后的颜色、关闭行为和焦点返回。原创礼盒仅在 specs 目录内供测试使用。
- ProductImageLoaderTests 检查并发、取消、内存、禁止缓存和连续切换传输配置。HomeAnimationDownloadTests 核对独立下载会话及响应策略。Release 扫描覆盖动效调试入口。
