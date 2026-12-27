import Foundation
import Login

/// ATAuthSDK 的主线程接口边界。集成包持有 SDK 配置、宿主控制器与 TXCustomModel，
/// App 的邀请码仅放在自有 banner 中。禁止在此打印或落盘 SDK 回调字典。
@MainActor
protocol AliyunCarrierSDK: AnyObject {
    typealias Reply = @MainActor ([AnyHashable: Any]) -> Void

    func configure(complete: @escaping Reply)
    func accelerate(seconds: TimeInterval, allowed: @escaping @MainActor () -> Bool, complete: @escaping Reply)
    func authorize(_ page: CarrierLoginPresentation, timeout: TimeInterval,
                   action: @escaping @MainActor (CarrierPageAction) -> Void, complete: @escaping Reply)
    func dismiss()
}

enum CarrierPageAction {
    case provider(String)
    case document(String)
    case help
    case sms
}

/// 授权页控件的事件不是登录结果。只接受本次用户操作对应的令牌。
@MainActor
final class AliyunCarrierLogin: CarrierLoginProvider {
    typealias Complete = @MainActor (CarrierLoginChoice) -> Void
    private enum Setup { case pending, ready, failed }
    private enum Phase { case idle, waiting, preparing, ready, authorizing, delivered }

    private let sdk: any AliyunCarrierSDK
    private let now: @MainActor () -> Int64
    private var setup = Setup.pending
    private var phase = Phase.idle
    private var serial: UInt64 = 0
    private var waiting: (@MainActor (Bool) -> Void)?
    private var completion: Complete?
    private var consent = CarrierConsent()
    private var shown = false

    init(sdk: any AliyunCarrierSDK,
         now: @escaping @MainActor () -> Int64 = { Int64(Date().timeIntervalSince1970 * 1000) }) {
        self.sdk = sdk
        self.now = now
        sdk.configure { [weak self] result in
            guard let self, setup == .pending else { return }
            setup = Self.code(result) == "600000" ? .ready : .failed
            startIfReady()
        }
    }

    func prepare(_ ready: @escaping @MainActor (Bool) -> Void) {
        guard phase == .idle else { return ready(false) }
        serial &+= 1
        waiting = ready
        phase = .waiting
        startIfReady()
    }

    private func startIfReady() {
        guard phase == .waiting, setup != .pending else { return }
        guard setup == .ready else { return prepared(false) }
        phase = .preparing
        let attempt = serial
        // 运营商环境检查可能晚于离开页面、超时或撤回同意。真正预取前还要核对这次请求。
        sdk.accelerate(seconds: 3, allowed: { [weak self] in
            guard let self else { return false }
            return serial == attempt && phase == .preparing
        }, complete: { [weak self] result in
            guard let self, attempt == serial, phase == .preparing else { return }
            prepared(Self.code(result) == "600000")
        })
    }

    private func prepared(_ ready: Bool) {
        let callback = waiting
        waiting = nil
        phase = ready ? .ready : .idle
        callback?(ready)
    }

    func present(_ page: CarrierLoginPresentation, complete: @escaping Complete) {
        guard phase == .ready else { return complete(.otherPhone) }
        phase = .authorizing
        completion = complete
        consent = CarrierConsent()
        let attempt = serial
        sdk.authorize(page, timeout: 3, action: { [weak self] action in
            guard let self, attempt == serial, phase == .authorizing else { return }
            selected(action, on: page)
        }, complete: { [weak self] result in
            guard let self, attempt == serial, phase == .authorizing else { return }
            receive(result, versions: page.versions)
        })
    }

    private func selected(_ action: CarrierPageAction, on page: CarrierLoginPresentation) {
        switch action {
        case .help: finish(.help)
        case .sms: finish(.otherPhone)
        case let .document(kind):
            if ["privacy", "agreement"].contains(kind) {
                finish(.agreement(kind))
            }
        case let .provider(name):
            if page.alternateProviders.contains(name) {
                finish(.provider(name))
            }
        }
    }

    private func receive(_ result: [AnyHashable: Any], versions: LegalVersions) {
        let code = Self.code(result)
        switch code {
        case "600001":
            shown = true
        case "700000", "700010", "700020":
            finish(.cancelled)
        case "700001":
            finish(.otherPhone)
        case "700004", "700009":
            // 运营商协议由 SDK 展示，查看链接本身不等于同意。
            return
        case "600000":
            guard shown, let token = result["token"] as? String,
                  let auth = CarrierAuthorization(token: token, versions: versions, agreedAt: consent.authorizedAt)
            else { return finish(.otherPhone) }
            finish(.authorized(auth))
        default:
            if !shown || !consent.accept(code, checked: Self.checked(result), at: now()) {
                finish(.otherPhone)
            }
        }
    }

    private static func code(_ result: [AnyHashable: Any]) -> String {
        if let code = result["resultCode"] as? String {
            return code
        }
        return (result["resultCode"] as? NSNumber)?.stringValue ?? ""
    }

    private static func checked(_ result: [AnyHashable: Any]) -> Bool? {
        guard let value = result["isChecked"] as? NSNumber, CFGetTypeID(value) == CFBooleanGetTypeID() else {
            return nil
        }
        return value.boolValue
    }

    private func finish(_ choice: CarrierLoginChoice) {
        phase = .delivered
        let callback = completion
        completion = nil
        callback?(choice)
    }

    func dismiss() {
        let needsDismiss = phase == .authorizing || phase == .delivered
        serial &+= 1
        waiting = nil
        completion = nil
        consent = CarrierConsent()
        shown = false
        phase = .idle
        if needsDismiss {
            sdk.dismiss()
        }
    }
}

private struct CarrierConsent {
    private var tickedAt: Int64?
    private var confirming = false
    private(set) var authorizedAt: Int64?

    mutating func accept(_ code: String, checked: Bool?, at now: Int64) -> Bool {
        switch code {
        case "700003":
            // SDK 的初始状态必须是未勾选。旧版勾选事件无布尔字段时记录交互时刻，
            // 真正提交还必须有 700002 的 isChecked=true。
            tickedAt = checked == false ? nil : now
            authorizedAt = nil
            confirming = false
        case "700002":
            authorizedAt = checked == true ? tickedAt : nil
            if checked != true {
                tickedAt = nil
            }
        case "700006":
            confirming = true
            authorizedAt = nil
        case "700007":
            confirming = false
        case "700008":
            guard confirming else { return false }
            confirming = false
            tickedAt = now
            authorizedAt = now
        default:
            return false
        }
        return true
    }
}
