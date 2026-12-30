import Combine
import Foundation

/// 统一客服出口要的系统能力（App 给；都在主线程调用）。
@MainActor
public protocol CustomerServicePorts: AnyObject {
    /// /v1/config.kf.url（生效配置：当前 → LKG → 包内）；没有为 nil。
    func kfUrl() -> String?
    /// 微信是否已装：yes / no / unknown（只查生成物登记的查询项；iOS 生成的 Info.plist 没有 LSApplicationQueriesSchemes，现为 unknown）。
    func wechatInstalled() -> String
    /// 经系统打开外部链接（UIApplication.open，不在 App 内 WebView 加载）；拉不起返回 false。
    func openExternal(_ url: String) async -> Bool
    /// 经 APP-07 统一写入口写剪贴板（先记自写 hash 并确认落盘）；返回是否写入。
    func copy(_ text: String) -> Bool
    /// 经 Router 打开帮助中心（Help，h5）。
    func openHelp()
}

/// 正在显示的客服半屏（`serial` 每次打开或换版式都加一；按钮回调捕获它，过期的点击不生效）。
public struct CsSheet: Equatable, Sendable, Identifiable {
    public let serial: Int
    public let decision: CsDecision
    public let fromRoute: String

    public var id: Int {
        serial
    }
}

/// 统一客服出口（brief §2.9，G20，BR-ID-04 细则「未安装微信时」、BR-ID-33 细则、AC-S1-88 ④ / AC-S1-134 ④）。三端 Core 一个入口 `open`，
/// 能直接打开就交给微信。只有未装、打开失败、无可用链接时才显示半屏。
/// - 决策只看 kf.url 与微信是否已装（`CsEntryDecision`）；链接原样 kf.url（`CsLink`），不拼任何账号标识与发起页路由名；
/// - 已装或未知时尝试通用链接；打不开则提供重试、复制和帮助。
/// - 未装 → CsWechatMissing（不直接打开链接）；kf 缺失或不是 https → 只有【去帮助中心】的降级半屏；
/// - 复制客服链接只走统一写入口，成功提示 cs.copy_link.done（半屏里 polite 播报一次，A17）；
/// - 桥 cs.open（APP-14）复用 `openForBridge`（返回 opened）。
@MainActor
public final class CustomerServiceEntry: ObservableObject {
    public static let copied = "cs.copy_link.done"
    public static let copyFailed = "me.copy_failed"
    static let failed = "failed"

    @Published public private(set) var sheet: CsSheet?
    @Published public private(set) var toast: MeNotice?
    private weak var ports: CustomerServicePorts?
    private var serials = 0
    private var opening: Task<Bool, Never>?

    public init(ports: CustomerServicePorts) {
        self.ports = ports
    }

    private func nextSerial() -> Int {
        serials += 1
        return serials
    }

    /// 原样 kf.url（G20：不拼账号标识，也不拼发起页路由名）。
    private func link(_ fromRoute: String) -> String? {
        ports?.kfUrl().map { CsLink.build(kfUrl: $0, fromRoute: fromRoute, account: [:]) }
    }

    /// 已装或状态未知时直接尝试。未装和没有可用链接时立即给出当前可做的操作。
    public func open(from route: String) {
        _ = begin(from: route, isCurrent: { true })
    }

    /// 自有 H5 和原生入口复用同一次系统调用。失去页面归属后不再展示失败半屏。
    public func openForBridge(
        from route: String, isCurrent: @escaping @MainActor () -> Bool = { true }
    ) async -> Bool {
        guard isCurrent(), let attempt = begin(from: route, isCurrent: isCurrent) else { return false }
        return await attempt.value
    }

    private func current(_ serial: Int) -> CsSheet? {
        sheet?.serial == serial ? sheet : nil
    }

    public func openWechat(_ serial: Int) {
        guard let sheet = current(serial), sheet.decision.openUrl != nil else { return }
        _ = begin(from: sheet.fromRoute, isCurrent: { [weak self] in self?.current(serial) != nil })
    }

    private func begin(
        from route: String, isCurrent: @escaping @MainActor () -> Bool
    ) -> Task<Bool, Never>? {
        if let opening {
            return opening
        }
        guard let ports, isCurrent() else { return nil }
        let decision = CsEntryDecision.model(kfUrl: link(route), wechat: ports.wechatInstalled(), openResult: nil)
        toast = nil
        guard let target = decision.openUrl, decision.sheetRaw == CsEntryDecision.handoff else {
            sheet = CsSheet(serial: nextSerial(), decision: decision, fromRoute: route)
            return nil
        }
        let attempt = Task { @MainActor [weak self, weak ports] in
            defer {
                // invalidate 已经释放旧任务。它的异步回调不能清除下一次尝试。
                if !Task.isCancelled {
                    self?.opening = nil
                }
            }
            guard let ports, !Task.isCancelled, isCurrent(), self?.link(route) == target else { return false }
            let opened = await ports.openExternal(target)
            guard let self, !Task.isCancelled, isCurrent(), link(route) == target else { return opened }
            if opened {
                sheet = nil
            } else {
                let failed = CsEntryDecision.model(kfUrl: target, wechat: ports.wechatInstalled(),
                                                   openResult: Self.failed)
                sheet = CsSheet(serial: nextSerial(), decision: failed, fromRoute: route)
            }
            return opened
        }
        opening = attempt
        return attempt
    }

    /// 【复制客服链接】：复制的是 kf.url 原串（同一入口），成功提示 cs.copy_link.done，写不进提示复制失败。
    public func copyLink(_ serial: Int) {
        guard let text = current(serial)?.decision.copyText, let ports else { return }
        let written = ports.copy(text)
        toast = MeNotice(written ? Self.copied : Self.copyFailed, id: nextSerial(), assertive: false)
    }

    /// 【去帮助中心】：关闭半屏后经 Router 打开 Help。
    public func goHelp(_ serial: Int) {
        guard current(serial) != nil else { return }
        invalidate()
        ports?.openHelp()
    }

    public func dismiss(_ serial: Int) {
        if current(serial) != nil {
            invalidate()
        }
    }

    public func consumeToast(_ id: Int) {
        if toast?.id == id {
            toast = nil
        }
    }

    /// 撤回同意、切换环境、会话换代：收起半屏与提示。
    public func invalidate() {
        opening?.cancel()
        opening = nil
        sheet = nil
        toast = nil
    }
}
