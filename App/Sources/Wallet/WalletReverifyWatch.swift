import Combine
import Foundation
import Me
import MeCore
import WalletCore

/// 只观察本页已有的核实提示和提现规则。无需修改资金请求、未决记录、短信校验和原表单的提交条件。
@MainActor
final class WalletReverifyWatch: ObservableObject {
    struct Trigger: Equatable {
        let owner: WalletOwner
        let noticeID: Int?
        let manual: Bool
    }

    @Published private(set) var trigger: Trigger?
    private var failure: Trigger?
    private var blocked: Trigger?
    private var resolved: Trigger?

    var resolvedID: Int? {
        resolved?.noticeID
    }

    private var signals = Set<AnyCancellable>()
    private var flowSignal: AnyCancellable?

    init?(_ object: AnyObject) {
        switch object {
        case let withdrawal as WithdrawController:
            observe(withdrawal.flow)
            withdrawal.$state.sink { [weak self, weak withdrawal] state in
                guard let self, let withdrawal else { return }
                let denied = state.rules?.canWithdraw == false && state.rules?.blockCode == 10010
                blocked = denied ? Trigger(owner: withdrawal.owner, noticeID: nil, manual: false) : nil
                update()
            }.store(in: &signals)
        case let payout as PayoutAccountController:
            observe(payout.flow)
        case let identity as RealNameController:
            identity.$state.sink { [weak self] state in
                self?.received(state.error, owner: state.owner, manual: false)
            }.store(in: &signals)
        case let deletion as MePageHost<DeleteAccountController>:
            deletion.$controller.sink { [weak self] controller in
                let identity = controller.identity
                let manual = identity.scope != DeletionScope.full || identity.source == .riskNotice
                    || identity.source == .forceUpdate
                self?.observe(controller.flow, manual: manual)
            }.store(in: &signals)
        default: return nil
        }
    }

    private func observe(_ flow: SensitiveFlow, manual: Bool = false) {
        flowSignal = flow.$state.sink { [weak self] state in
            let notice = state.phase == .pending ? state.pendingNotice : state.error
            self?.received(notice, owner: state.owner, manual: manual)
        }
    }

    private func received(_ notice: Notice?, owner: WalletOwner, manual: Bool) {
        if let notice, notice.key == Reverification.errorKey {
            failure = Trigger(owner: owner, noticeID: notice.id, manual: manual)
        } else {
            failure = nil
        }
        update()
    }

    private func update() {
        let candidate = failure ?? blocked
        if candidate == nil {
            resolved = nil
        }
        let next = candidate == resolved ? nil : candidate
        if next != trigger {
            trigger = next
        }
    }

    func completed(_ value: Trigger) {
        guard trigger == value else { return }
        resolved = value
        update()
    }
}
