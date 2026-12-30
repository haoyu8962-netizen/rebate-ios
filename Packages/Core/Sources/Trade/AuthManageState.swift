import CouliNetwork
import Foundation

public extension AuthManageController {
    /// 授权管理页列出的平台（需要用户授权的：淘宝、拼多多；京东不列，BR-ID-22）。
    static let platforms = ["taobao", "pdd"]
    static let genericKey = "error.50001"
    static let authFailedKey = "error.30104.credential_invalid"
    static let networkKey = "buy.timeout"

    func consumeToast() {
        state.toast = nil
    }

    /// 在后台到达、还没提示的失败。分享页据此区分「服务端已拒绝」与「没有拿到结果」。
    var delayedNotice: PurchaseToast? {
        notices.pending
    }

    /// 导航已离开本页，即使 App 仍在后台也不再补发旧提示。
    func covered() {
        notices.cancel()
        if state.toast != nil {
            state.toast = nil
        }
    }
}

extension AuthManageController {
    func deliverPendingNotice() {
        if let notice = notices.take() {
            state.toast = notice
        }
        watchAttempt()
    }

    func awaitConfirmation(_ platform: String) {
        state.begin(platform, .confirming)
        watchAttempt()
    }

    /// 本页此刻可见、授权还没有结果时登记，被覆盖或在后台时不能取得提示资格。新开的页面在构造时就收到等待状态，
    /// 那时还没登记为可见页，所以首次加载时再登记一次。
    func watchAttempt() {
        if state.busyPlatform != nil, state.stage != .refreshingBindings, canPresentResult {
            notices.watch()
        }
    }

    func done(_ key: String, traceId: String? = nil) {
        state.busyPlatform = nil
        if let notice = notices.finish(key, traceId: traceId, visible: canPresentResult) {
            state.toast = notice
        }
    }
}

/// 本页仍在栈顶、只是 App 切到后台时到达的失败，等回前台再提示一次；被覆盖、出栈、换号就不再提示。
/// 这里只保留提示，不保留授权凭证和重试许可。
struct AuthManageNotices {
    private enum Delivery {
        case idle
        case watching
        case delayed(PurchaseToast)
    }

    private var serial = 0
    private var delivery = Delivery.idle

    /// 还没回前台提示的失败。
    var pending: PurchaseToast? {
        guard case let .delayed(notice) = delivery else { return nil }
        return notice
    }

    mutating func begin() {
        delivery = .watching
    }

    /// 被覆盖后又回到本页，或等待上一页提交的确认：结果由本页提示。已攒下的提示不覆盖。
    mutating func watch() {
        if case .idle = delivery {
            delivery = .watching
        }
    }

    mutating func cancel() {
        delivery = .idle
    }

    mutating func finish(_ key: String, traceId: String?, visible: Bool) -> PurchaseToast? {
        serial += 1
        let notice = PurchaseToast(key: key, traceId: traceId, id: serial)
        if !visible, case .watching = delivery {
            delivery = .delayed(notice)
        } else {
            delivery = .idle
        }
        return visible ? notice : nil
    }

    mutating func take() -> PurchaseToast? {
        guard let notice = pending else { return nil }
        delivery = .idle
        return notice
    }
}

/// 授权管理的一行（BR-ID-17 细则「授权管理页」）。
public struct AuthManageRow: Equatable, Sendable {
    public let platform: String
    /// 只有两种文案：active 已授权，其余未授权（失效不另写「已失效」）。
    public var authorized: Bool
    /// blocked 且用户未被封禁：不给【去授权】，行下方 error.30153 +【联系客服】（AuthManageBlocked）。
    public var blocked: Bool

    var blockingAuthorization: AuthManageRow {
        AuthManageRow(platform: platform, authorized: false, blocked: true)
    }

    /// 【去授权】只给未授权、未停用的行。
    public var canAuthorize: Bool {
        !authorized && !blocked
    }
}

/// 授权管理页的阶段。
public enum AuthManagePhase: String, Sendable {
    case loading
    case content
    case error
}

/// 获取授权地址、等待系统凭证、等待服务器绑定响应和刷新列表是不同阶段。
public enum AuthManageStage: Sendable, Equatable {
    case requestingAddress
    case waitingForCredential
    case confirming
    case refreshingBindings
}

/// 只转交本次授权已确认的拒绝原因。凭证、授权地址和服务端返回体不进入上一个页面。
public enum AuthorizationRefusal: Equatable, Sendable {
    case blocked
    case conflict
    case unavailable(Int)

    init?(_ code: Int, data: TradeObject) {
        switch code {
        case 30153: self = .blocked
        case 30151: self = .conflict
        case 30101, 30102:
            guard TJSON.string(data["reason"]) == TradeConstants.authUnavailable else { return nil }
            self = .unavailable(code)
        default: return nil
        }
    }
}

/// 授权管理页状态。
public struct AuthManageState {
    public var phase: AuthManagePhase = .loading
    public var rows: [AuthManageRow] = []
    public var busyPlatform: String? {
        didSet {
            if busyPlatform == nil {
                stage = nil
            }
        }
    }

    public private(set) var stage: AuthManageStage?
    public internal(set) var refusal: AuthorizationRefusal?
    public internal(set) var externalPlatform: String?
    mutating func finishExternal(_ platform: String?) {
        externalPlatform = platform
        busyPlatform = nil
    }

    public var confirmingPlatform: String? {
        stage == .confirming ? busyPlatform : nil
    }

    mutating func begin(_ platform: String, _ stage: AuthManageStage) {
        if stage == .requestingAddress {
            refusal = nil
            externalPlatform = nil
        }
        busyPlatform = platform
        self.stage = stage
    }

    /// 列表加载失败的文案键（按实际错误映射，共性第 23 条）：42901 → error.42901，5xxxx → 对应错误，传输失败 → 网络错误。
    public var errorKey: String?
    /// 列表加载失败要展示的 trace（只有 5xxxx 带 trace6；其余为 nil）。
    public var errorTraceId: String?
    public var toast: PurchaseToast?
    /// 42901 限时禁用（Retry-After，缺省 5 秒）：列表【重试】与【去授权】都不可点，到期自动恢复（共性第 11 条）。
    public var rateLimited = false

    public init() {}

    /// 只有确实读到了授权列表，外跳来源才可发出刷新通知。列表投影和错误显示遵循原规则。
    @MainActor
    mutating func applyBindings(_ result: ApiResult, preserving blocked: Set<String>) -> Bool {
        refusal = nil
        switch result {
        case let .success(data, _, _):
            let items = TJSON.parse(data)?["items"]
            rows = AuthManageController.rows(TJSON.objects(items)).map {
                blocked.contains($0.platform) ? $0.blockingAuthorization : $0
            }
            phase = .content
            errorKey = nil
            errorTraceId = nil
            return items is [TradeObject]
        case let .failure(rawCode, _, data, traceId, effect, _):
            // 42901 由执行器按 Retry-After 禁用，5xxxx 带 trace6，非强更的 10405 按 50001。
            let code = NonForcedUpdate.pageCode(code: rawCode, effect: effect)
            let fields = TJSON.parse(data) ?? [:]
            refusal = AuthorizationRefusal(code, data: fields)
            errorKey = OpenErrorAction.map(code: code, data: fields).textKey
                ?? AuthManageController.genericKey
            errorTraceId = (50000...59999).contains(code) ? traceId : nil
            phase = .error
        default:
            errorKey = AuthManageController.networkKey
            errorTraceId = nil
            phase = .error
        }
        return false
    }
}

public extension AuthManageController {
    /// listUnionBindings 的投影：没有返回的平台按未授权。
    static func rows(_ items: [TradeObject]) -> [AuthManageRow] {
        platforms.map { platform in
            let status = items.first { TJSON.string($0["platform"]) == platform }.flatMap { TJSON.string($0["status"]) }
            return AuthManageRow(
                platform: platform, authorized: status == TradeConstants.active, blocked: status == "blocked"
            )
        }
    }
}
