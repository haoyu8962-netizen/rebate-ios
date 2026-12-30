import Clipboard
import Foundation
import Login
import MeCore

struct InviteConfirmation {
    let owner: MeIdentity?
    let session: UInt64
    let epoch: UInt64
}

extension AppClipboard {
    /// BR-INV-04：提示条只在实际展示时记录 24 小时去重，不保存或上传剪贴板原文。
    func offerInvite(_ code: String, text: String, origin: String, autoTask: Bool) {
        guard origin == currentOrigin(),
              deps.privacy() == .consented, overlayClear(), !blockActive else { return }
        let owner: MeIdentity?
        if deps.guest() {
            if let me = inviteAccount, me.inviteDecision(code).kindRaw != InviteLinkDecision.login {
                return
            }
            owner = nil
        } else {
            guard let me = inviteAccount, !me.inviteBindGate.active, me.inviteBindingOwner == nil,
                  me.inviteDecision(code).kindRaw == InviteLinkDecision.inviteBackfill else { return }
            owner = me.currentIdentity
        }
        let fingerprint = fingerprints.digest(text, create: true)
        let decision = InviteDedupDecision.decide(
            manual: !autoTask, entry: nil, fingerprint: fingerprint,
            selfWritten: { ledger.hashes().contains($0) }, recentlyPrompted: inviteHistory.recentlyPrompted
        )
        guard decision.show else { return }
        if decision.record, let fingerprint {
            let saved = inviteHistory.record(fingerprint)
            if autoTask, !saved {
                return
            }
        }
        let context = InviteConfirmation(owner: owner, session: deps.sessionGeneration(), epoch: deps.networkEpoch())
        counter += 1
        result = ClipboardResult(id: counter, origin: origin, kind: .inviteConfirm(code: code), inviteContext: context)
    }

    /// 确认只消费当前提示。游客不自动打开登录页，会员用点击前固定的归属校验邀请，一次点击至多发一次。
    func confirmInvite(_ id: Int64) {
        guard let prompt = current(id), case let .inviteConfirm(code) = prompt.kind,
              let context = prompt.inviteContext, overlayClear(), !blockActive, watcher.inForeground else { return }
        result = nil
        guard context.session == deps.sessionGeneration(), context.epoch == deps.networkEpoch() else { return }
        guard let owner = context.owner else {
            guard deps.guest() else { return }
            if let me = inviteAccount, me.inviteDecision(code).kindRaw != InviteLinkDecision.login {
                return
            }
            pendingInvite.set(code)
            return
        }
        guard !deps.guest(), let me = inviteAccount, me.isCurrent(owner) else { return }
        bindConfirmedInvite(code, origin: prompt.origin, owner: owner, me: me)
    }

    private func bindConfirmedInvite(_ code: String, origin: String, owner: MeIdentity, me: AppMe) {
        let screen = screenGen
        Task { @MainActor [weak self] in
            guard let self, screenGen == screen, watcher.inForeground,
                  currentOrigin() == origin, overlayClear() else { return }
            let outcome = await me.bindInviter(code, key: UUID().uuidString.lowercased(), owner: owner)
            guard screenGen == screen, watcher.inForeground, currentOrigin() == origin,
                  overlayClear(), result == nil, me.isCurrent(owner) else { return }
            switch outcome {
            case .bound: show(origin, .notice(AppShareTexts().text("invite.bound_toast")))
            case let .failure(message): show(origin, .notice(message))
            case .discarded: break
            }
        }
    }
}
