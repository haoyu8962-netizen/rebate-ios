#if !COULI_CARRIER_LINK || !STAGING || !DEBUG
#error("This adapter is only for the isolated, unsigned Staging validation target.")
#endif

import ATAuthSDK
import Login
import UIKit

/// 注册闭包本身不读取资料。仅在隐私同意、共享契约和应用配置都满足后构造 SDK。
@MainActor
enum NumberAuthAssembly {
    /// 获批的客户端材料从调用方在内存中提供，校验工程不提供任何实值。
    static var source: (@MainActor () -> NumberAuthInputs?)?

    static func provider() -> (any AliyunCarrierSDK)? {
        guard let inputs = source?() else { return nil }
        return NumberAuthBridge(inputs: inputs)
    }
}

@MainActor
private final class NumberAuthBridge: AliyunCarrierSDK {
    private let handler = TXCommonHandler.sharedInstance()
    private var inputs: NumberAuthInputs?
    private let documents: NumberAuthDocuments
    private var authorization: NumberAuthPage?
    private var dismissing = false

    init(inputs: NumberAuthInputs) {
        handler.getReporter().setConsolePrintLoggerEnable(false)
        self.inputs = inputs
        documents = NumberAuthDocuments(inputs: inputs)
    }

    func configure(complete: @escaping Reply) {
        guard let inputs else { return complete([:]) }
        self.inputs = nil
        handler.setAuthSDKInfo(inputs.applicationInfo) { raw in
            Self.forwardStatus(raw, to: complete)
        }
    }

    func accelerate(seconds: TimeInterval, allowed: @escaping @MainActor () -> Bool, complete: @escaping Reply) {
        guard allowed(), authorization == nil, !dismissing, seconds > 0 else { return complete([:]) }
        handler.checkEnvAvailable(with: .loginToken) { [weak self] raw in
            guard let self, allowed() else { return }
            guard let raw, NumberAuthEvent(raw).code == "600000" else { return complete([:]) }
            handler.accelerateLoginPage(withTimeout: seconds) { raw in
                Self.forwardStatus(raw, to: complete)
            }
        }
    }

    func authorize(_ page: CarrierLoginPresentation, timeout: TimeInterval,
                   action: @escaping @MainActor (CarrierPageAction) -> Void, complete: @escaping Reply) {
        guard !dismissing, authorization == nil, documents.versions == page.versions,
              let controller = Self.modalHost() else { return complete([:]) }
        let display = NumberAuthPage(documents: documents, action: action)
        let model = display.build(page)
        authorization = display
        let receive: ([AnyHashable: Any]) -> Void = { [weak self, weak display] raw in
            guard let self, let display, authorization === display else { return }
            let event = NumberAuthEvent(raw)
            if event.code == "600000", !display.fits {
                action(.sms)
                return
            }
            complete(event.reply)
        }
        handler.getLoginToken(withTimeout: timeout, controller: controller, model: model, complete: receive)
    }

    func dismiss() {
        guard let display = authorization else { return }
        authorization = nil
        display.detach()
        dismissing = true
        handler.cancelLoginVC(animated: false) { [weak self] in
            self?.dismissing = false
        }
    }

    private static func forwardStatus(_ raw: [AnyHashable: Any], to complete: Reply) {
        complete(["resultCode": NumberAuthEvent(raw).code])
    }

    private static func modalHost() -> UIViewController? {
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
            .filter { $0.activationState == .foregroundActive }
        guard scenes.count == 1, let window = scenes.first?.keyWindow,
              let controller = window.rootViewController, controller.viewIfLoaded?.window === window,
              controller.presentedViewController == nil, !controller.isBeingDismissed,
              controller.transitionCoordinator == nil else { return nil }
        return controller
    }
}

/// 隔离工程的确定签名优先于原工程带默认参数的初始化器。其它构建不编译本文件。
extension CarrierLoginRuntime {
    convenience init() {
        self.init(makeProvider: NumberAuthAssembly.provider)
    }
}
