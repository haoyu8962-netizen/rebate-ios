import CouliNetwork
import Foundation

/// APP-18。SDK 在原生授权页绘制号码、认证来源及运营商条款。此处没有手机号输入或回传入口。
@MainActor
public protocol CarrierLoginProvider: AnyObject {
    func prepare(_ ready: @escaping @MainActor (Bool) -> Void)
    func present(_ page: CarrierLoginPresentation, complete: @escaping @MainActor (CarrierLoginChoice) -> Void)
    func dismiss()
}

public struct CarrierLoginPresentation: Sendable {
    weak var model: LoginViewModel?
    public let versions: LegalVersions
    public let previousMethod: String?
    public let alternateProviders: [String]
    public var confirmation: LoginConfirmationAction {
        .oneTap
    }

    @MainActor
    public var inviteBanner: LoginInviteBanner? {
        model.map { LoginInviteBanner(model: $0) }
    }
}

public enum CarrierLoginChoice {
    case authorized(CarrierAuthorization)
    case otherPhone
    case cancelled
    case provider(String)
    case agreement(String)
    case help
}

/// 一个页面实例只发起一次预取。只有 SDK 在期限内就绪才弹出授权页。授权页自身没有倒计时。
@MainActor
public final class CarrierLoginSession {
    enum Phase { case idle, preparing, presenting, awaitingCommit, finished }

    private var provider: (any CarrierLoginProvider)?
    private let allowed: @MainActor () -> Bool
    private var readyDeadline: Task<Void, Never>?
    private(set) var phase = Phase.idle

    public init(provider: any CarrierLoginProvider, allowed: @escaping @MainActor () -> Bool) {
        self.provider = provider
        self.allowed = allowed
    }

    func start(_ page: CarrierLoginPresentation, stillHere: @escaping @MainActor () -> Bool,
               completion: @escaping @MainActor (CarrierLoginChoice) -> Void) {
        guard phase == .idle, let provider else { return }
        guard allowed(), stillHere() else {
            cancel()
            return
        }
        phase = .preparing
        readyDeadline = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(3)) } catch { return }
            self?.expire()
        }
        provider.prepare { [weak self] ready in
            guard let self, phase == .preparing, let provider = self.provider else { return }
            readyDeadline?.cancel()
            readyDeadline = nil
            guard ready, allowed(), stillHere() else {
                cancel()
                return
            }
            phase = .presenting
            provider.present(page) { [weak self] choice in
                guard let self, phase == .presenting else { return }
                phase = .awaitingCommit
                let presented = self.provider
                self.provider = nil
                presented?.dismiss()
                guard phase == .awaitingCommit, allowed(), stillHere() else {
                    cancel()
                    return
                }
                // 切回短信等操作仍然可以在提交任务开始前作废这次授权。
                if case .authorized = choice {
                    return completion(choice)
                }
                phase = .finished
                completion(choice)
            }
        }
    }

    func expire() {
        if phase == .preparing {
            cancel()
        }
    }

    public func cancel() {
        let wasActive = phase == .preparing || phase == .presenting
        phase = .finished
        readyDeadline?.cancel()
        readyDeadline = nil
        let current = provider
        provider = nil
        if wasActive {
            current?.dismiss()
        }
    }

    func claim() -> Bool {
        guard phase == .awaitingCommit else { return false }
        phase = .finished
        return allowed()
    }
}

extension LoginViewModel {
    func prepareCarrierLogin() {
        guard let session = config.carrier, session.phase == .idle, eligibleForCarrier,
              let legal = service.carrierLegal, legal.validForCarrier else { return }
        let owner = service.owner
        let options = CarrierLoginPresentation(model: self, versions: legal, previousMethod: config.previousMethod,
                                               alternateProviders: providers.filter(oauthEnabled))
        service.activeCarrier = session
        session.start(options, stillHere: { [weak self] in
            guard let self, owner.isValid, legal == service.carrierLegal else { return false }
            return eligibleForCarrier
        }, completion: { [weak self] choice in
            self?.carrierSelected(choice, page: options)
        })
    }

    private var eligibleForCarrier: Bool {
        acceptingInput && !config.restricted && !config.sessionExpired && step == .phone && phoneText.isEmpty
            && !sending && !submitting && !service.busy && !service.isLoggingOut && dialog == nil
            && oauthProvider == nil && !agreed
    }

    private func carrierSelected(_ choice: CarrierLoginChoice, page: CarrierLoginPresentation) {
        switch choice {
        case .cancelled, .otherPhone:
            break
        case let .provider(name):
            if page.alternateProviders.contains(name) {
                startOAuth(name)
            }
        case let .agreement(type):
            if ["privacy", "agreement"].contains(type) {
                config.onAgreement(type)
            }
        case .help:
            config.onHelp()
        case let .authorized(authorization):
            completeCarrierLogin(authorization, versions: page.versions)
        }
    }

    private func completeCarrierLogin(_ authorization: CarrierAuthorization, versions: LegalVersions) {
        let attempt = service.owner
        let generation = inputGeneration
        submitting = true
        Task { @MainActor [weak self] in
            guard let self, generation == inputGeneration else { return }
            defer {
                if inputGeneration == generation {
                    submitting = false
                }
            }
            guard acceptingInput, !config.restricted, !agreed, step == .phone, attempt.isValid,
                  config.carrier?.claim() == true,
                  service.carrierLegal == versions, let form = authorization.consume(for: versions) else { return }
            let result = await service.submitPhone(form)
            guard inputGeneration == generation, result.stateRaw != LoginOutcome.useSMS else { return }
            handleLogin(result)
        }
    }
}

extension LoginService {
    /// 协议库存在但尚未准备好时不沿用初始版本。
    var carrierLegal: LegalVersions? {
        if let displayedLegal {
            return displayedLegal()
        }
        return legal
    }
}
