import Foundation

/// 本地 SDK 的边界。只有启用了百川的测试工程才提供系统实现。不传用户资料，不接管一般 URL。
@MainActor
public protocol BaichuanAuthorizationService: AnyObject {
    func start(_ reply: @escaping @MainActor (Bool) -> Void)
    func authorize(appKey: String, reply: @escaping @MainActor (BaichuanAuthResult) -> Void)
    func handleCallback(_ url: URL) -> Bool
}

/// APP-23 / CAP-TB-05 (f)。授权可用不代表商品 SDK 跳转已经通过 CAP-TB-11。
@MainActor
public final class BaichuanAuthorization: BaichuanAdapter {
    public enum Phase: Sendable, Equatable {
        case disabled, waitingForNetwork, initializing, failed, ready
    }

    private struct Attempt {
        let id: UUID
        let continuation: CheckedContinuation<BaichuanAuthResult, Never>
        let timeout: Task<Void, Never>
    }

    private let service: BaichuanAuthorizationService
    private let callbackScheme: String
    private let lifetime: Duration
    private var reachable = false
    private var startID: UUID?
    private var attempt: Attempt?
    private var initializationTimeout: Task<Void, Never>?
    private var startupFailed: (@MainActor () -> Void)?
    public private(set) var phase = Phase.disabled

    public init?(service: BaichuanAuthorizationService, callbackScheme: String, lifetime: Duration = .seconds(600)) {
        let suffix = callbackScheme.dropFirst("tbopen".count)
        guard callbackScheme.hasPrefix("tbopen"), !suffix.isEmpty,
              suffix.utf8.allSatisfy({ (48...57).contains($0) }), lifetime > .zero else { return nil }
        self.service = service
        self.callbackScheme = callbackScheme
        self.lifetime = lifetime
    }

    /// 只由 PrivacyGate 的联盟步骤打开。未得到网络许可时不触碰 SDK 单例。
    public func consented(onStartupFailure: @escaping @MainActor () -> Void) {
        guard phase == .disabled else { return }
        startupFailed = onStartupFailure
        phase = .waitingForNetwork
    }

    public func networkChanged(available: Bool) {
        guard phase != .disabled else { return }
        reachable = available
        if available, phase == .waitingForNetwork {
            _ = initialize()
        }
    }

    public func withdraw() {
        phase = .disabled
        startID = nil
        reachable = false
        startupFailed = nil
        initializationTimeout?.cancel()
        initializationTimeout = nil
        if let attempt {
            finish(attempt.id, .cancelled)
        }
    }

    public var ready: Bool {
        reachable && phase == .ready
    }

    public var supportsSdkToken: Bool {
        ready && attempt == nil
    }

    public func initialize() -> Bool {
        guard phase == .waitingForNetwork, reachable else { return ready }
        phase = .initializing
        let id = UUID()
        startID = id
        initializationTimeout = Task { @MainActor [weak self] in
            do { try await Task.sleep(for: .seconds(30)) } catch { return }
            self?.initialized(id, success: false)
        }
        service.start { [weak self] success in
            self?.initialized(id, success: success)
        }
        return ready
    }

    private func initialized(_ id: UUID, success: Bool) {
        guard startID == id, phase == .initializing else { return }
        startID = nil
        initializationTimeout?.cancel()
        initializationTimeout = nil
        phase = success ? .ready : .failed
        let report = startupFailed
        startupFailed = nil
        if !success {
            report?()
        }
    }

    public func retryInitIfFailed() -> Bool {
        guard reachable, phase == .failed else { return ready }
        phase = .waitingForNetwork
        return initialize()
    }

    /// 本次只验证授权接口，不把未经验证的商品链接交给 SDK，不宣称已拉起。
    public func open(_: String) -> BaichuanOpenResult {
        ready ? .failed : .initFailed
    }

    public func authorize(appKey: String) async -> BaichuanAuthResult {
        guard !Task.isCancelled else { return .cancelled }
        guard supportsSdkToken, !appKey.isEmpty,
              appKey.rangeOfCharacter(from: .whitespacesAndNewlines.union(.controlCharacters)) == nil
        else { return .failed }
        let id = UUID()
        let lifetime = lifetime
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                guard !Task.isCancelled else { return continuation.resume(returning: .cancelled) }
                let timer = Task { @MainActor [weak self] in
                    do { try await Task.sleep(for: lifetime) } catch { return }
                    self?.finish(id, .failed)
                }
                attempt = Attempt(id: id, continuation: continuation, timeout: timer)
                service.authorize(appKey: appKey) { [weak self] result in
                    self?.finish(id, result)
                }
            }
        } onCancel: {
            Task { @MainActor [weak self] in self?.finish(id, .cancelled) }
        }
    }

    private func finish(_ id: UUID, _ result: BaichuanAuthResult) {
        guard let attempt, attempt.id == id else { return }
        self.attempt = nil
        attempt.timeout.cancel()
        attempt.continuation.resume(returning: result)
    }

    /// 回调交给百川自行核验。授权凭证只来自此轮 SDK 完成回调，永远不从 URL 解析。
    public func handle(_ url: URL) -> Bool {
        guard url.scheme?.lowercased() == callbackScheme else { return false }
        // 自有回调即使迟到、没有授权任务或 SDK 未接手，也不能流入普通深链、日志或浏览器。
        if phase == .ready, attempt != nil, url.user == nil, url.password == nil {
            _ = service.handleCallback(url)
        }
        return true
    }
}
