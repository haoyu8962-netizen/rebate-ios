import Combine
import CouliNetwork
import Foundation
import WalletCore

/// 只读核实状态，按一次用户操作执行一次比对。无论通过还是取消，都不执行被拦截的原业务。
@MainActor
public final class ReverifyController: ObservableObject {
    public struct Context {
        public let owner: RequestOwnership
        public let current: @MainActor () -> Bool
        public let passed: @MainActor () -> Void
        public let contact: @MainActor () -> Void

        public init(owner: RequestOwnership, current: @escaping @MainActor () -> Bool,
                    passed: @escaping @MainActor () -> Void, contact: @escaping @MainActor () -> Void) {
            self.owner = owner
            self.current = current
            self.passed = passed
            self.contact = contact
        }
    }

    @Published public private(set) var step: Reverification.Step = .idle
    @Published public internal(set) var busy = false
    @Published public internal(set) var message: TextLine?
    public let gate: RetryAfterGate
    let api: MeApi
    let context: Context
    let authorization: ReverifyAuthorization?
    let requests = MeRequests()
    var task: Task<Void, Never>?
    var timeout: Task<Void, Never>?
    var turn = UUID()
    var left = false
    var waitingForAuthorization = false
    var foreground = true
    var activation: CheckedContinuation<Void, Never>?
    var timeoutMillis: Int64 = 600_000

    public init(api: MeApi, context: Context, gate: RetryAfterGate, authorization: ReverifyAuthorization?,
                manualOnly: Bool = false) {
        self.api = api
        self.context = context
        self.gate = gate
        self.authorization = authorization
        if manualOnly {
            step = .manual
        }
    }

    var current: Bool {
        foreground && !left && context.current()
    }

    public func load() {
        guard current, !busy, step == .idle || step == .failed else { return }
        guard !gate.active else {
            step = .failed
            message = TextLine("error.42901")
            return
        }
        step = .loading
        begin()
        send(ApiCall(operationId: Reverification.status, requiresSession: true)) { controller, result in
            controller.loaded(result)
        }
    }

    private func loaded(_ result: ApiResult) {
        busy = false
        guard case let .success(data, _, _) = result,
              let next = Reverification.decode(data, supported: { authorization?.available($0) == true }) else {
            step = .failed
            fail(result)
            return
        }
        step = next
        if next == .passed {
            context.passed()
        }
    }

    public func contact() {
        guard current, !busy, step == .manual else { return }
        context.contact()
    }

    public func verify(_ input: String) {
        guard current, !busy, !gate.active, case .identity = step else { return }
        guard Reverification.validID(input) else { message = TextLine("error.20001"); return }
        let value = input.trimmingCharacters(in: .whitespacesAndNewlines)
        begin()
        check(Reverification.post(Reverification.idCheck, values: ["id_no": value]))
    }

    func begin() {
        turn = UUID()
        busy = true
        message = nil
    }

    func send(_ call: ApiCall, receive: @escaping @MainActor (ReverifyController, ApiResult) -> Void) {
        let ticket = turn
        requests.send(api, call, probe: gate.probe(), expected: context.owner) { [weak self] result in
            guard let self, turn == ticket, !left else { return }
            guard current else { pause(); return }
            receive(self, result)
        }
    }

    func check(_ call: ApiCall?) {
        guard let call else {
            busy = false
            message = TextLine("error.20001")
            return
        }
        send(call) { controller, result in
            controller.checked(result)
        }
    }

    private func checked(_ result: ApiResult) {
        busy = false
        switch result {
        case let .success(data?, _, _):
            guard (try? JSONDecoder().decode(Reverification.Passed.self, from: data))?.passed == true else {
                step = .failed
                message = TextLine("wallet.load_failed")
                return
            }
            step = .passed
            context.passed()
        case let .failure(20005, _, data, _, _, _):
            mismatch(data)
        case let .failure(10010, _, data, _, _, _):
            if let data, (try? JSONDecoder().decode(Reverification.Method.self, from: data))?.method == "manual" {
                step = .manual
            } else {
                // 当前方式发生变化。只刷新服务端判断，不重发身份证号或授权凭证。
                step = .idle
                load()
            }
        default:
            fail(result)
        }
    }

    private func mismatch(_ data: Data?) {
        guard let data, let count = try? JSONDecoder().decode(ReverifyCount.self, from: data),
              count.limit > 0, (0...count.limit).contains(count.remaining) else {
            step = .failed
            message = TextLine("error.20005")
            return
        }
        if count.remaining == 0 {
            step = .manual
            message = TextLine("reverify.id.fail_limit", strings: ["fail_limit": String(count.limit)])
        } else {
            message = TextLine("error.20005", strings: ["fail_remaining": String(count.remaining)])
        }
    }

    func fail(_ result: ApiResult) {
        busy = false
        switch result {
        case let .failure(42901, _, _, _, effect, _):
            gate.start(effect.disableMillis ?? MeCodes.defaultRetryMillis)
            message = TextLine("error.42901")
        case .failure(20004, _, _, _, _, _), .failure(50305, _, _, _, _, _):
            message = TextLine("error.20004")
        case .failure(20001, _, _, _, _, _):
            message = TextLine("error.20001")
        case .failure(40901, _, _, _, _, _):
            message = TextLine("error.40901")
            step = .failed
        default:
            // 网络中断时比对是否已执行未知。只给重新查询入口，避免把同一次输入再算一次。
            step = .failed
            message = TextLine("wallet.load_failed")
        }
    }

    public func setForeground(_ active: Bool) {
        guard !left else { return }
        foreground = active
        if active {
            resumeActivation()
            if step == .idle {
                load()
            }
        } else {
            pause()
        }
    }

    func resumeActivation() {
        let continuation = activation
        activation = nil
        continuation?.resume()
    }

    public func pause() {
        guard !waitingForAuthorization, !left, busy else { return }
        invalidate()
        step = .idle
    }

    public func leave() {
        guard !left else { return }
        left = true
        invalidate()
        step = .idle
    }

    private func invalidate() {
        turn = UUID()
        requests.cancelAll()
        stopAuthorization()
        message = nil
        busy = false
    }
}
