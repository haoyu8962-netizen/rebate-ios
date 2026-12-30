import Combine
import CouliNetwork
import Foundation

/// 隐私中心【撤回 AI 服务同意】（BR-AI-13）：先问服务端此刻是否同意过，同意过才显示；确认后记一条 accepted=false。
/// 没有成功就不算撤回：入口保留、对话不动，用户可以再点。身份、环境或同意版本变化时整个作废。
@MainActor
public final class AgentConsentWithdrawal: ObservableObject {
    public enum Outcome: Equatable, Sendable {
        case done, limited, failed
    }

    @Published public private(set) var visible = false
    @Published public private(set) var confirmationID: UUID?
    public var confirming: Bool {
        confirmationID != nil
    }

    @Published public private(set) var busy = false
    /// 结果提示，界面显示后调 `consumeOutcome` 清掉。
    @Published public private(set) var outcome: Outcome?
    public let gate: RetryAfterGate

    private var remote: AgentServing?
    private var owner: RequestOwnership?
    private var version: Int?
    private var generation = 0
    private let withdrawn: (RequestOwnership) -> Void

    /// `withdrawn`：服务端记下撤回后，同一身份的 AI 对话同步清空、停止生成。
    public init(gate: RetryAfterGate? = nil, withdrawn: @escaping (RequestOwnership) -> Void) {
        self.gate = gate ?? RetryAfterGate()
        self.withdrawn = withdrawn
    }

    /// 打开隐私中心时调用。AI 助手没开放时不显示，也不发请求。
    public func refresh(client: ApiClient, owner: RequestOwnership, availability: AgentAvailability) async {
        await refresh(remote: AgentRemote(client: client, owner: owner), owner: owner, availability: availability)
    }

    func refresh(remote: AgentServing, owner: RequestOwnership, availability: AgentAvailability) async {
        discardIfChanged(owner, availability: availability)
        guard !busy, !confirming, availability.available, let version = availability.consentVersion else { return }
        self.remote = remote
        self.owner = owner
        self.version = version
        generation += 1
        let mine = generation
        let result = await remote.request(ApiCall(operationId: "getCurrentAgentSession"))
        guard mine == generation else { return }
        switch result {
        // 服务端明确说没有 AI 同意，或 AI 助手不对本人开放。10004 也用于隐私协议要重新同意，那时 AI 同意可能还有效。
        case let .failure(10004, _, data, _, _, _)
            where AgentChatController.dictionary(data)?["consent_type"] as? String == "ai_third_party":
            visible = false
        case .failure(30501, _, _, _, _, _): visible = false
        // 其余查不到结论时照常给出入口，不因为网络问题挡住撤回。
        default: visible = true
        }
        if !visible {
            confirmationID = nil
        }
    }

    public func discardIfChanged(_ current: RequestOwnership, availability: AgentAvailability) {
        guard let owner else { return }
        if owner != current || !availability.available || version != availability.consentVersion {
            reset()
        }
    }

    public func reset() {
        generation += 1
        remote = nil
        owner = nil
        version = nil
        visible = false
        confirmationID = nil
        busy = false
        outcome = nil
        gate.reset()
    }

    public func ask() {
        guard visible, !confirming, !busy, !gate.active else { return }
        confirmationID = UUID()
    }

    public func cancel(_ id: UUID) {
        guard confirmationID == id else { return }
        confirmationID = nil
    }

    /// 在按钮回调中同步认领本次确认。下一轮事件中的系统关闭回写和旧页面按钮不能取消或确认别人的操作。
    @discardableResult
    public func confirm(_ id: UUID?) -> Task<Void, Never>? {
        guard let id, id == confirmationID, visible, !busy, !gate.active,
              let remote, let owner, let version else { return nil }
        confirmationID = nil
        guard let body = AgentChatController.encode([
            "type": "ai_third_party", "version": version, "accepted": false,
            "channel": "privacy_center", "client_at": ISO8601DateFormatter().string(from: Date()),
        ]) else {
            outcome = .failed
            return nil
        }
        busy = true
        generation += 1
        let mine = generation
        return Task { @MainActor in
            guard mine == generation else { return }
            let result = await remote.request(ApiCall(operationId: "recordConsent", body: body))
            settle(result, owner: owner, generation: mine)
        }
    }

    private func settle(_ result: ApiResult, owner: RequestOwnership, generation mine: Int) {
        if case .success = result {
            // 离开页面或换页后才回来也要清：服务端已经撤回，按发起时的身份处理。
            withdrawn(owner)
        }
        guard mine == generation else {
            settleLate(result, owner: owner)
            return
        }
        busy = false
        switch result {
        case .success:
            visible = false
            outcome = .done
        case let .failure(42901, _, _, _, effect, _):
            gate.start(effect.disableMillis ?? 5000)
            outcome = .limited
        default: outcome = .failed
        }
    }

    /// 等结果时配置、版本或身份变了，入口已经收起：没撤回成必须说，否则用户会以为撤回了，而服务端仍记着同意。
    private func settleLate(_ result: ApiResult, owner: RequestOwnership) {
        guard case .success = result else {
            outcome = .failed
            return
        }
        // 撤回前发出的查询可能还说「同意过」，不能让它把入口带回来。
        guard self.owner == owner, !busy else { return }
        generation += 1
        visible = false
        confirmationID = nil
    }

    public func consumeOutcome() {
        outcome = nil
    }
}
