import CouliNetwork
import Foundation
import Session

/// 并号完成时原账号已停用。即便页面已离开，App 仍需按原归属清待办、同步新会话。
public struct BindMergeChange: Equatable, Sendable {
    public let source: BindPhoneOwner
    public let generation: UInt64
    /// 成功响应但令牌未能安全保存时，弃用已被服务端吊销的原会话，让用户重新登录。
    public let saved: Bool
}

extension BindPhoneService {
    /// BR-ID-06。只由用户确认并入时调用。和本账号的绑手机请求互斥，绝不复用验证码。
    func merge(_ owner: BindPhoneOwner, ticket: String, completion: @escaping (BindPageAction) -> Void) {
        guard isCurrent(owner), let account = owner.account, store.bound(generation: owner.request.generation) != true
        else { return completion(.silent) }
        isolateGate(owner)
        guard !writeGated(owner) else { return completion(.notice(textKey: "error.42901", trace6: "")) }
        guard writing.insert(account).inserted else {
            return completion(.notice(textKey: SensitiveTexts.retryLater, trace6: ""))
        }
        let key = newKey()
        let probe = gate.probe()
        let saved = SavedGeneration()
        Task { @MainActor [self] in
            let result = await client.mergeAccount(
                ticket: ticket, idempotencyKey: key, expected: owner.request, sendAllowed: probe.allowed,
                onSessionSaved: { saved.record($0) }
            )
            writing.remove(account)
            let action = settleMerge(owner, result: result, generation: saved.value, gated: probe.gated(result))
            completion(action)
        }
    }

    private func settleMerge(_ owner: BindPhoneOwner, result: ApiResult, generation: UInt64?,
                             gated: Bool) -> BindPageAction {
        if let generation {
            guard client.sessionGeneration == generation else { return .silent }
            if client.isolatedSessionScope == Session.SessionScope.full {
                store.recordBindSucceeded(generation: generation)
            }
            onMergeChange?(BindMergeChange(source: owner, generation: generation, saved: true))
            return .silent
        }
        guard isCurrent(owner) else { return .silent }
        if case let .sessionNotSaved(reason, _) = result,
           reason == LocalRejectReason.invalidSessionTokens || reason == LocalRejectReason.sessionSaveFailed {
            if client.signOut(expectedGeneration: owner.request.generation) == .signedOut {
                onMergeChange?(BindMergeChange(source: owner, generation: owner.request.generation &+ 1, saved: false))
            }
            return .silent
        }
        if gated {
            return .notice(textKey: "error.42901", trace6: "")
        }
        if case let .failure(code, _, _, _, _, _) = result {
            settle(owner, result: result, kind: .other)
            // 并号的 30411 只表示凭据失效或条件已变。即使响应夹带票据也不再次弹出并号。
            switch code {
            case 30411, 10010, 20001:
                return .notice(textKey: "error.\(code)", trace6: "")
            default:
                return BindOutcomes.map(result, phase: .submit, gated: false).0
            }
        }
        // 回包丢失可能已并入。凭据仅用一次，不自动重发、不为并号创建本地待确认卡。
        return .notice(textKey: BindPhoneKeys.mergeUnavailable, trace6: "")
    }
}
