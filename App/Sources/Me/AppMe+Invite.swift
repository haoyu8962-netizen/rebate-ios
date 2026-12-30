import Foundation
import Login
import MeCore
import Router

/// 仅支持当前会员、当前补填页的一次性预填。绝不写进导航参数、待办或游客的待绑定码。
struct InvitePrefill {
    let owner: MeIdentity
    let code: String
}

extension AppMe {
    var canPromote: Bool {
        guard !hidesPromotion, currentIdentity.member, sessionScope() == "full",
              let profile = deps.repo.me(of: currentIdentity),
              profile.riskState == "normal", let code = profile.inviteCode else { return false }
        return code.range(of: "^[2-9A-HJ-NP-Z]{6}$", options: .regularExpression) != nil
    }

    func inviteDecision(_ rawCode: String) -> InviteLinkDecision {
        let owner = currentIdentity
        let allowed = privacy.routerPrivacy == .consented && isCurrent(owner)
            && (owner.level == MeLevel.guest || (owner.member && sessionScope() == "full"))
        let profile = allowed && owner.member ? deps.repo.me(of: owner) : nil
        return InviteLinkDispatcher.decide(InviteLinkInput(
            rawCode: rawCode, consented: allowed, guest: owner.level == MeLevel.guest,
            ownCode: profile?.inviteCode,
            eligible: profile != nil && availableRoutes().contains("InviteBackfill")
        ))
    }

    func receiveInviteLink(_ rawCode: String) {
        syncIdentity()
        let decision = inviteDecision(rawCode)
        switch decision.kindRaw {
        case InviteLinkDecision.login:
            guard let code = decision.code, let login else { return }
            login.pendingInvite.set(code)
            if router.path.last?.route != "Login" {
                router.open(RouteRequest(route: "Login", from: .inApp))
            }
        case InviteLinkDecision.inviteBackfill:
            if let code = decision.code {
                openInvitePrefilled(code)
            }
        case InviteLinkDecision.home:
            router.open(RouteRequest(route: "Home", from: .inApp))
        default:
            break
        }
    }

    func openInvitePrefilled(_ code: String) {
        let owner = currentIdentity
        let decision = inviteDecision(code)
        guard decision.kindRaw == InviteLinkDecision.inviteBackfill,
              let normalized = decision.code else { return }
        let opened = router.open(RouteRequest(route: "InviteBackfill", from: .inApp))
        guard opened.kind == .open, let page = router.path.last, page.route == "InviteBackfill",
              !page.readonly, isCurrent(owner) else { return }
        invitePrefills[page.id] = InvitePrefill(owner: owner, code: normalized)
    }

    func consumeInvitePrefill(_ page: UUID) -> String? {
        guard let prefill = invitePrefills.removeValue(forKey: page),
              router.path.last?.id == page, router.path.last?.route == "InviteBackfill",
              isCurrent(prefill.owner), inviteDecision(prefill.code).kindRaw == InviteLinkDecision.inviteBackfill
        else { return nil }
        return prefill.code
    }
}
