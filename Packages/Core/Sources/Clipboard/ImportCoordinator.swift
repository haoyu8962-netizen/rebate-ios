import Foundation

/// BR-ID-16。准备情况全部由页面和生命周期提供，判断前不接触系统剪贴板。
public struct ImportEnvironment: Equatable, Sendable {
    public var privacyAgreed: Bool
    public var route: String?
    public var homeRoot: Bool
    public var modal: String
    public var pageReady = false
    public var interactive = false
    public var focused = false
    public var webSuppressed = false
    public var throttled = false
    public var configEnabled: Bool

    public init(privacyAgreed: Bool, route: String?, homeRoot: Bool, modal: String, config: [String: Any]) {
        self.privacyAgreed = privacyAgreed
        self.route = route
        self.homeRoot = homeRoot
        self.modal = modal
        configEnabled = Self.autoReadEnabled(config)
    }

    /// 平台候选开关只参与商品过滤。兼容已有的端级停用标记，任一端级开关明确关闭即停。
    public static func autoReadEnabled(_ config: [String: Any]) -> Bool {
        let features = config["features"] as? [String: Any]
        let clipboard = features?["clipboard"] as? [String: Any]
        let automatic = clipboard?["auto_read"] as? [String: Any]
        let flags = features?["flags"] as? [String: Any]
        return ClipboardReadPolicy.flag(automatic?["ios"]) != false
            && ClipboardReadPolicy.flag(flags?["clipboard.enabled.ios"]) != false
    }

    public var target: Bool {
        (route == "Home" && homeRoot) || route == "AgentChat"
    }

    public var sensitive: Bool {
        ClipboardSensitive.sensitive(route: route, overlay: modal) || route == "InviteBackfill"
    }

    public var canDeliver: Bool {
        target && pageReady && focused && interactive && modal == ClipboardSensitive.overlayNone
            && privacyAgreed && configEnabled && !webSuppressed && !throttled
    }
}

/// 03 §4.6。一次真正进入前台只创建一个待处理轮次。用户手动粘贴不占用自动任务的轮次。
@MainActor
public final class ImportCoordinator {
    public private(set) var inForeground = false
    public private(set) var round: Int64 = 0
    public private(set) var readThisForeground = false
    public private(set) var pending = false
    private var started = false
    private var event = ClipboardReadPolicy.eventColdStart
    private let evaluate: @MainActor (_ event: String, _ round: Int64) -> Void

    public init(evaluate: @escaping @MainActor (_ event: String, _ round: Int64) -> Void) {
        self.evaluate = evaluate
    }

    /// scene 的前台事件；冷启动没有先收到前台事件时，active 会补建。
    public func willEnterForeground() {
        guard !inForeground else { return }
        event = started ? ClipboardReadPolicy.eventForeground : ClipboardReadPolicy.eventColdStart
        started = true
        inForeground = true
        round += 1
        pending = true
        readThisForeground = false
    }

    public func onActive() {
        if !inForeground {
            willEnterForeground()
        }
        pageReady()
    }

    public func pageReady() {
        guard inForeground, pending else { return }
        evaluate(event, round)
    }

    public func onBackground() {
        guard inForeground else { return }
        pending = false
        inForeground = false
        round += 1
    }

    /// 先在主线程占用，再进入读取端口。等待目标窗口就绪可以重试，敏感页或已就绪的非目标页本轮到此结束。
    public func claim(_ round: Int64, environment env: ImportEnvironment, preference: ClipboardAutoSwitch) -> Bool {
        guard round == self.round, inForeground, pending, !readThisForeground else { return false }
        if env.sensitive || (env.pageReady && !env.target) || !env.privacyAgreed || !env.configEnabled
            || !preference.isOn || env.webSuppressed || env.throttled {
            consume(round)
            return false
        }
        guard env.canDeliver else { return false }
        consume(round)
        return true
    }

    public func consume(_ round: Int64) {
        guard round == self.round, inForeground else { return }
        pending = false
        readThisForeground = true
    }
}

public typealias ClipboardWatcher = ImportCoordinator
