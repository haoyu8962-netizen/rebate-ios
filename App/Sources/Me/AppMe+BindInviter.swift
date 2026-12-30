import CouliNetwork
import Foundation
import Login
import MeCore

enum InviteBindOutcome: Equatable {
    case bound
    case failure(String)
    case discarded
}

extension AppMe {
    /// 仅供已明确点击确认的用户操作。来自剪贴板和补填页的请求共用会话归属、并发保护和限流。
    func bindInviter(_ input: String, key: String, owner: MeIdentity) async -> InviteBindOutcome {
        let texts = AppShareTexts()
        guard sceneActive, privacy.routerPrivacy == .consented, !routing.mustShowForceUpdate,
              owner.member, let request = owner.request, isCurrent(owner), sessionScope() == "full",
              currentIdentity == owner, inviteBindingOwner != owner else { return .discarded }
        guard availableRoutes().contains("InviteBackfill") else { return .failure(texts.text("hub.ineligible")) }
        guard !inviteBindGate.active else { return .failure(texts.text("error.42901")) }
        let decision = inviteDecision(input)
        guard decision.kindRaw == InviteLinkDecision.inviteBackfill, let code = decision.code,
              let data = try? JSONEncoder().encode(["invite_code": code]),
              let body = String(data: data, encoding: .utf8) else { return .failure(texts.text("error.30401")) }

        inviteBindingOwner = owner
        defer {
            if inviteBindingOwner == owner {
                inviteBindingOwner = nil
            }
        }
        let call = ApiCall(operationId: "bindInviter", body: body, idempotencyKey: key)
        let result = await client.send(
            call, isValid: { true }, sendAllowed: inviteBindGate.sendAllowed, expected: request
        )
        guard isCurrent(owner), currentIdentity == owner else { return .discarded }
        return applyInviteBinding(result, code: code)
    }

    private func applyInviteBinding(_ result: ApiResult, code: String) -> InviteBindOutcome {
        let texts = AppShareTexts()
        switch result {
        case .success:
            inviteBound = true
            if login?.pendingInvite.peek() == code {
                login?.pendingInvite.remove()
            }
            ensurePromotionStatus(force: true)
            return .bound
        case let .failure(error, _, _, _, effect, _):
            if error == 42901 {
                inviteBindGate.start(effect.disableMillis ?? 5000)
            }
            if [30402, 30404, 30409].contains(error) {
                ensurePromotionStatus(force: true)
            }
            let reason = texts.text("error.\(error)")
            return .failure(reason.isEmpty ? texts.text("login.network_retry") : reason)
        default:
            return .failure(texts.text("login.network_retry"))
        }
    }
}
