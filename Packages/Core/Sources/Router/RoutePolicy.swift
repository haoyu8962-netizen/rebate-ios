import Foundation

/// 守卫用到的路由名单。名单的唯一维护处在规划，这里逐条注明出处；改名单先改规划与契约。
public enum RoutePolicy {
    public static let home = "Home"
    public static let login = "Login"
    public static let bindPhone = "BindPhone"
    public static let messages = "Messages"
    public static let forceUpdate = "ForceUpdate"
    public static let realName = "RealName"
    public static let externalPage = "ExternalPage"
    public static let webPage = "WebPage"

    /// 已停用、改落到别处的路由（旧路由 → 新路由，参数不带过去）。负责人 2026-12-18 定不做找回订单（未转链等原因没跟踪到的订单
    /// 找不回来，联盟订单跟踪已足够）：FindOrder 统一改落 Help。契约 routes.json 仍登记 FindOrder（待契约仓库删除），
    /// 所以旧版首页配置、推送、深链、JSBridge nav.open 和登记过的 pending_action 都可能还带着它，Router.open 一律先换成新路由。
    public static let retiredRoutes: [String: String] = ["FindOrder": "Help"]

    /// 路由名若已停用，换成新落点（参数丢弃、来源不变）；否则原样返回。凡是从外部数据构造请求的地方（Router.open、深链解析、
    /// 推送回查结果、恢复 pending_action）都先过这里。
    public static func retiring(_ request: RouteRequest) -> RouteRequest {
        retiredRoutes[request.route].map { RouteRequest(route: $0, from: request.sourceKind) } ?? request
    }

    /// 一级 Tab 的根路由（首页 / AI 助手 / 订单 / 我的，APP-02b 外壳）。Router 打开它们时切 Tab、清空导航栈，不入栈（R1-05）。
    public static let tabRootRoutes: [String] = ["Home", "AgentChat", "OrderList", "Me"]

    /// 基本模式可达的路由：首页、搜索、商品详情与五个无需登录的页面（03 §4.4「无需登录的页面」，BR-ID-02）。
    public static let basicModeRoutes: Set<String> = [
        "Home", "Search", "ProductDetail", "Settings", "PrivacyCenter", "Agreement", "About", "Help",
    ]

    /// 「未决时可读路由」：隐私闸门未决时（首启弹窗、二次说明打开期间）只认 App 内来源、只读放行
    /// （原因码 privacy_undecided_readonly）；深链、推送、pending_action 仍等待。目前只有协议页（BR-ID-11：
    /// 同意前只允许请求协议文本与配置；BR-ID-11 细则「包内协议副本」）。
    /// TODO(N-14): 名单的唯一维护处应在规划 / 契约（三端统一裁定，暂只有 Agreement）。
    public static let privacyUndecidedReadableRoutes: Set<String> = ["Agreement"]

    /// 强更检查结果未知时可打开的只读页面（BR-ID-10 细则「路由入口矩阵」）。
    public static let updateUnknownReadonlyRoutes: Set<String> = [
        "Home", "Search", "ProductDetail", "LinkLanding", "OrderList", "OrderDetail", "Wallet",
        "WithdrawRecords", "Ledger", "Earnings", "Messages", "Rules", "Help", "Notice", "Agreement", "About",
    ]

    /// 低于最低版本时只放行从强更页进入的这几个路由（03 §4.1）。
    public static let forceUpdateSecondaryRoutes: Set<String> = [
        "PrivacyCenter", "Agreement", "Login", "DeleteAccount",
    ]

    /// 不登记 pending_action 的路由：四个需二次验证的操作及其前置步骤（BR-ID-10 细则「不适用的动作」）。
    /// 缺前置时只进前置页，完成后回到发起页，由用户重新点击。
    public static let noPendingActionRoutes: Set<String> = [
        "Withdraw", "PayoutAccount", "LaborAgreement", "RealName", "DeleteAccount", "Reverify",
    ]

    /// 资金、身份与个人信息副本页不接受外部预填，丢弃全部参数后照常打开（03 §4.4）。
    public static let paramsDroppedRoutes: Set<String> = [
        "Withdraw", "PayoutAccount", "LaborAgreement", "RealName", "DataCopy", "Reverify",
    ]
}

/// 版本号比较：按点分隔的十进制整数逐段比较，缺的段按 0。
enum AppVersion {
    /// `version` 不低于 `minimum` 时为 true；任一方解析不了按 false（保守：当作版本过低）。
    static func isAtLeast(_ version: String, _ minimum: String) -> Bool {
        guard let lhs = parse(version), let rhs = parse(minimum) else {
            return false
        }
        let count = max(lhs.count, rhs.count)
        for index in 0..<count {
            let left = index < lhs.count ? lhs[index] : 0
            let right = index < rhs.count ? rhs[index] : 0
            if left != right {
                return left > right
            }
        }
        return true
    }

    private static func parse(_ text: String) -> [Int]? {
        let parts = text.split(separator: ".", omittingEmptySubsequences: false)
        guard !parts.isEmpty else { return nil }
        var numbers: [Int] = []
        for part in parts {
            guard !part.isEmpty, part.allSatisfy(\.isASCII), let number = Int(part), number >= 0 else {
                return nil
            }
            numbers.append(number)
        }
        return numbers
    }
}
