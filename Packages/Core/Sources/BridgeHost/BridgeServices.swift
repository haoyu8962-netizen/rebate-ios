import Foundation

/// 业务能力（App 实现：Router、ApiClient、Tracker、PermissionRequester 等）。没有接上的能力返回 90001，不臆造实现。
/// 全部在主线程调用。
@MainActor
public protocol BridgeServices: AnyObject {
    /// app.getEnv 的 result（不含任何「审核中」「隐藏返利」类标记）。
    func env() -> [String: Any]
    /// app.getConfig：只返回给 H5 白名单里的键。
    func config(keys: [String]) -> BridgeOutcome
    /// 以下三个经 ApiClient 发请求的能力都带上调用有效性（`validity`），请求在等待结束、重试、真正发出之前都要核对它
    /// （APP-04 三端共性第 22 条）。
    func user(validity: BridgeCallValidity) async -> BridgeOutcome
    /// auth.getH5Token：readOnly 时只申请只读作用域（强更检查不是 OK / 低于推荐，BR-ID-32 细则「只读作用域」）；令牌不缓存。
    func h5Token(readOnly: Bool, validity: BridgeCallValidity) async -> BridgeOutcome
    /// auth.login：等登录页结束再结算；完成登录时结果带本次登录保存的会话归属键（`BridgeOutcome.boundAccountKey`，APP-04 共性 68）。
    func login() async -> BridgeOutcome
    /// net.signedRequest：已过 signed_paths 白名单；原生签名代发。bodyJson 是 H5 给的 body 原样序列化的 JSON（没有时为 nil）。
    func signedRequest(
        method: String,
        path: String,
        bodyJson: String?,
        validity: BridgeCallValidity
    ) async -> BridgeOutcome
    /// nav.open：经 Router（in_app 入口）；readOnlyPagesOnly = 强更未知，只开只读页面，开不了以 90500 结束。
    func navOpen(route: String, paramsJson: String, readOnlyPagesOnly: Bool) async -> BridgeOutcome
    func clipboardWrite(text: String) -> BridgeOutcome
    func clipboardRead() async -> BridgeOutcome
    func setClipboardAutoDetect(enabled: Bool) -> BridgeOutcome
    func pushStatus() async -> BridgeOutcome
    /// perm.request：只走 PermissionRequester；isStillValid 一路传进去，出队、说明结束、调系统接口前各查一次（三端共性第 14 条）。
    func requestPermission(type: String, isStillValid: @escaping @MainActor () -> Bool) async -> BridgeOutcome
    /// track.event：只接受 Tracker 生成函数白名单里的事件；不在白名单的丢弃（不报错，TODO(N-22)）。
    func track(name: String) -> BridgeOutcome
    /// 被拒的调用记埋点 bridge_call（只记契约方法名与错误码）。
    func reportRejected(method: String, code: Int)
}

/// 容器自身的界面能力（TrustedWebView 实现）。
@MainActor
public protocol BridgeUI: AnyObject {
    func toast(text: String, long: Bool)
    func showLoading(text: String?)
    func hideLoading()
    /// 应用标题栏设置。全部字段都生效才返回 true；有本端做不到的字段时什么都不改、返回 false（宿主回 90001，三端共性第 23 条）。
    func setNavBar(_ bar: BridgeNavBar) -> Bool
    func close()
}
