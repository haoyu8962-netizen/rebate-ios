import Foundation
import Privacy
import Push

/// 仅用于独立联调工程。令牌只保存在本次同意周期内，只供 PushTokenReporter 读取。
@MainActor
protocol PushRegistrationDriver: AnyObject {
    func prepare(_ completion: @escaping @MainActor (Bool) -> Void)
    func listen(_ changed: @escaping @MainActor () -> Void)
    func register(_ token: Data)
    func registrationID(_ completion: @escaping @MainActor (String?) -> Void)
    func disconnect()
}

/// start 只从 PrivacyGate 的 push 步骤进入。前台和点通知授权后的检查只读状态，不能代替同意或申请权限。
@MainActor
final class StagedPushSource: PushTokenSource {
    private let authorized: @MainActor () async -> Bool
    private let makeDriver: @MainActor (PrivacyGate) -> PushRegistrationDriver?
    private weak var gate: PrivacyGate?
    private var driver: PushRegistrationDriver?
    private var consented = false
    private var checking: Task<Void, Never>?
    private var lifetime: UUID?
    private enum Phase { case idle, requesting, checkingPermission, registered }
    private var phase = Phase.idle
    private var ready: Bool {
        phase == .registered
    }

    private var hasDevice = false
    private var latestQuery: UUID?
    private var deadline: Task<Void, Never>?
    private let timeout: Duration
    private var registration: String?
    private var listeners: [UUID: @MainActor () -> Void] = [:]

    init(timeout: Duration = .seconds(20), authorized: @escaping @MainActor () async -> Bool,
         makeDriver: @escaping @MainActor (PrivacyGate) -> PushRegistrationDriver?) {
        self.authorized = authorized
        self.makeDriver = makeDriver
        self.timeout = timeout
    }

    func bind(to gate: PrivacyGate) {
        guard self.gate !== gate else { return }
        stop()
        self.gate = gate
        gate.onRenewalDeclined = { [weak self, weak gate] in
            MainActor.assumeIsolated {
                guard let self, let gate, self.gate === gate else { return }
                self.stop()
            }
        }
    }

    private var allowed: Bool {
        consented && gate?.allowsPush == true
    }

    func start() {
        guard !consented, gate?.allowsPush == true else { return }
        consented = true
        refresh()
    }

    func stop() {
        consented = false
        checking?.cancel()
        checking = nil
        disconnect()
    }

    /// 权限关闭时停用并丢弃令牌。重新开启后由下一次前台检查恢复。
    func refresh() {
        guard allowed else { return }
        checking?.cancel()
        checking = Task { @MainActor [weak self, authorized] in
            let enabled = await authorized()
            guard let self, !Task.isCancelled, allowed else { return }
            checking = nil
            if !enabled {
                disconnect()
            } else if let lifetime {
                finishCheck(lifetime)
            } else {
                connect()
            }
        }
    }

    func current() -> String? {
        allowed && ready && hasDevice ? registration : nil
    }

    func subscribe(_ listener: @escaping @MainActor () -> Void) -> () -> Void {
        let id = UUID()
        listeners[id] = listener
        return { [weak self] in self?.listeners[id] = nil }
    }

    private func connect() {
        guard allowed, let gate, driver == nil, let service = makeDriver(gate) else { return }
        let id = UUID()
        lifetime = id
        phase = .requesting
        driver = service
        deadline = Task { @MainActor [weak self, timeout] in
            do {
                try await Task.sleep(for: timeout)
            } catch {
                return
            }
            guard let self, id == lifetime, !ready else { return }
            disconnect()
        }
        service.prepare { [weak self] accepted in
            guard let self, id == lifetime, phase == .requesting, allowed else { return }
            guard accepted else {
                disconnect()
                return
            }
            // SDK 回传可能在后台完成。注册 APNs 前重新读授权，不能沿用第一次检查。
            phase = .checkingPermission
            refresh()
        }
    }

    private func finishCheck(_ id: UUID) {
        guard allowed, lifetime == id else { return }
        switch phase {
        case .checkingPermission:
            deadline?.cancel()
            deadline = nil
            phase = .registered
            driver?.listen { [weak self] in self?.query(id) }
        case .registered:
            query(id)
        case .requesting, .idle:
            break
        }
    }

    /// 来自 UIApplicationDelegate 的设备令牌只交给 SDK。不能当作业务接口的 MobPush 注册号。
    func registered(_ device: Data) {
        guard allowed, ready, let lifetime, !device.isEmpty, let driver else { return }
        latestQuery = nil
        hasDevice = false
        driver.register(device)
        guard lifetime == self.lifetime, ready else { return }
        hasDevice = true
        query(lifetime)
    }

    func registrationFailed() {
        guard allowed, ready else { return }
        disconnect()
    }

    private func query(_ id: UUID) {
        guard allowed, lifetime == id, ready, hasDevice, let driver else { return }
        let request = UUID()
        latestQuery = request
        driver.registrationID { [weak self] value in
            guard let self, allowed, lifetime == id, latestQuery == request else { return }
            latestQuery = nil
            guard let value, !value.isEmpty, value.unicodeScalars.count <= 4096, !value.contains(where: \.isWhitespace),
                  value.unicodeScalars.allSatisfy({ !CharacterSet.controlCharacters.contains($0) }) else { return }
            publish(value)
        }
    }

    private func publish(_ value: String?) {
        guard registration != value else { return }
        registration = value
        for listener in Array(listeners.values) {
            listener()
        }
    }

    private func disconnect() {
        lifetime = nil
        deadline?.cancel()
        deadline = nil
        checking?.cancel()
        checking = nil
        phase = .idle
        hasDevice = false
        latestQuery = nil
        let old = driver
        driver = nil
        old?.disconnect()
        publish(nil)
    }
}

extension PrivacyGate {
    @MainActor var allowsPush: Bool {
        let status = state(now: Int64(Date().timeIntervalSince1970 * 1000))
        return status.decision == .consented && !status.mustPrompt
    }
}
