import Foundation

/// 网络层对外的回调。
public struct NetworkHooks: Sendable {
    /// 进强更（Update.on10405）：确需强更的 10405，或强更检查未知期间登录 / 刷新拿到 deletion_only（min 为 nil）。
    public var onForceUpdate: @Sendable (String?) async -> Void
    /// 每个错误 Effect（页面也能从 `ApiResult.failure` 拿到）。
    public var onEffect: @Sendable (ErrorEffect) async -> Void
    /// 10402：重新注册设备（APP-03b，ClientCore 的 DeviceRegistry.reRegister）；参数是被拒请求带的 X-Device-Id
    /// （单飞：同一个被拒的 device_id 只重新注册 1 次；已被换掉时直接返回 true）。返回 true 后沿用原键重放 1 次。
    /// `isValid`：触发这次重新注册的调用方有效性（桥调用或含桥调用的刷新窗口带上，APP-04 三端共性第 22、46 条；
    /// nil = 独立的原生调用方）。注册在内部等待后、读标识前、实际发送前检查，一个有效调用方都没有就停止这次恢复。
    public var reRegisterDevice: @Sendable (
        _ rejectedDeviceId: String?, _ isValid: (@Sendable () -> Bool)?
    ) async -> Bool
    /// 10402 且重新注册 / 重放预算已用完（重放、刷新重放再次收到 10402）：隔离这次请求所用的凭据，并把后续恢复交给
    /// 唯一一条注册退避链（APP-03b 共性 25）。原调用随即结束。只在调用仍属有效世代时调用。
    public var deviceRejected: @Sendable (_ rejectedDeviceId: String?) -> Void
    /// 单飞刷新成功、新令牌已保存（受限会话可能因此变为 full；APP-05a 共性 14）：带本次刷新所属的会话世代与刷新来源。
    /// App 在主线程核对世代仍是当前世代后同步 Router 的会话状态；来源是冷启动 / 版本恢复的受限会话屏障时再通知启动协调，
    /// 经 Router 守卫恢复待办（共性 19）。
    public var sessionRefreshed: @Sendable (_ generation: UInt64, _ origin: SessionRefreshOrigin) async -> Void
    /// 测试探针（APP-08 iOS r3g NEW-05）：组请求时会话准入判断通过之后、读设备凭据之前调用（不持任何锁）。生产不设。
    public var afterCredentialAdmission: @Sendable () -> Void = {}
    /// 导航票据（APP-12 G09，共性第 8、14、17 条）：每个逻辑调用开始时取一次（任意线程；App 给线程安全的读数：经 Router 的导航次数 + 进后台
    /// 次数），重放、刷新续发沿用。nil = 不取（测试与没接导航的组合）。
    public var navigationTicket: @Sendable () -> UInt64? = { nil }
    /// 10006 的统一落点（APP-12 G09，只此一处）：调用仍属有效作废世代、调用方有效性仍为真时，带入口取的导航票据与调用有效性交给 App；App 在
    /// 主线程核对票据与此刻一致、强更不在显示、栈顶不是 RiskNotice 后经 Router 打开 RiskNotice。作废接口解包出的原 10006 不经这里（只交回调用方）。
    /// `owner` 是请求发起时绑定的归属（账号 + 登录世代 + 作废世代，APP-12 R2-01）：App 只拿它与此刻的归属比较，不一致（同栈换账号、退出、
    /// 撤回、切环境之后）不导航、不记「因 10006 进入」。
    public var riskNotice: @Sendable (
        _ ticket: UInt64?, _ owner: RequestOwnership, _ stillValid: @escaping @Sendable () -> Bool
    ) async -> Void = { _, _, _ in }
    /// 用户点了登录或获取验证码（`ApiClient.loginTapOperations`），但设备还没注册、请求没有发出（device_not_ready）：每次逻辑调用通知一次，
    /// App 据此提前补一次设备注册（BR-ID-11）。在网络层的任意线程调用，接收方自己回主线程。
    /// 实机启动先不读任何账号，等隐私决定接入。
    public var startsPrivacyPaused = false
    /// BR-ID-11、12：用户级隐私补同意。已落服务端且请求的归属没变时才返回 true。
    public var privacyConsent: @Sendable (RequestOwnership) async -> Bool = { _ in false }
    public var loginDeviceMissing: @Sendable () -> Void = {}

    public init(
        onForceUpdate: @escaping @Sendable (String?) async -> Void = { _ in },
        onEffect: @escaping @Sendable (ErrorEffect) async -> Void = { _ in },
        reRegisterDevice: @escaping @Sendable (
            _ rejectedDeviceId: String?, _ isValid: (@Sendable () -> Bool)?
        ) async -> Bool = { _, _ in false },
        deviceRejected: @escaping @Sendable (_ rejectedDeviceId: String?) -> Void = { _ in },
        sessionRefreshed: @escaping @Sendable (
            _ generation: UInt64, _ origin: SessionRefreshOrigin
        ) async -> Void = { _, _ in }
    ) {
        self.onForceUpdate = onForceUpdate
        self.onEffect = onEffect
        self.reRegisterDevice = reRegisterDevice
        self.deviceRejected = deviceRejected
        self.sessionRefreshed = sessionRefreshed
    }
}
