import Combine
import CouliNetwork
import Foundation
import ProductSearch
import Purchase
import SwiftUI
import Trade

/// 一次分享授权点击，只对紧邻原分享页的授权管理目的地有效。沿用授权管理的真实绑定流程和服务端列表。
/// 列表原本已 active、其它平台已授权、点返回、应用回到前台都不能触发生成。
@MainActor
final class ShareAuthorizationReturn: ObservableObject {
    let origin: UUID
    let management: UUID
    let platform: String
    let code: Int
    let owner: RequestOwnership
    private(set) var confirmed: AuthManageRow?
    // 系统返回不经过 cancel 或 finish。凭据已提交、平台已接手或回查在途时，也要保留下一次显式点击的资格。
    var needsVerification: Bool {
        retryVerification || canRecheck || carriesExternalAttempt
    }

    private var retryVerification = false
    private var initiated = false
    private(set) var refusal: AuthorizationRefusal?
    /// 要在原分享页提示一次的失败。
    private var notice: Notice?
    private let rechecking: Bool
    private let permitted: () -> Bool
    private var observation: AnyCancellable?
    struct Notice {
        let key: String
        let traceId: String?
    }

    private enum Step {
        case idle, reading, launching, authorizing, binding, external, reloading, ended
    }

    @Published private var step = Step.idle

    init(origin: UUID, management: UUID, platform: String, code: Int, owner: RequestOwnership,
         rechecking previous: ShareAuthorizationReturn? = nil, permitted: @escaping () -> Bool) {
        self.origin = origin
        self.management = management
        self.platform = platform
        self.code = code
        self.owner = owner
        self.permitted = permitted
        // 初次进入时的 active 不能当作本次授权。只有同一分享页、账号和平台的失败回查能续接。
        rechecking = previous.map {
            $0.needsVerification && $0.origin == origin && $0.owner == owner
                && $0.code == code && $0.platform == platform && $0.management != management
        } ?? false
    }

    var confirming: Bool {
        step == .binding || step == .reloading
    }

    var ended: Bool {
        step == .ended
    }

    /// 只在已经交出凭据，或者确实打开了外部授权页后，才允许另一次点击续查。
    private var canRecheck: Bool {
        step == .binding || step == .external || step == .reloading
    }

    private var carriesExternalAttempt: Bool {
        rechecking && platform == "pdd" && step != .ended
    }

    /// 取走提示。结果未明时本对象还要留着回查，同一条提示不能在每次回到分享页时重复出现。
    func takeNotice() -> Notice? {
        defer { notice = nil }
        return notice
    }

    /// 停在进度页时说明的原因：已收到明确失败就说这个失败，否则说明为什么需要授权。
    func reason(_ texts: SearchTexts) -> String {
        let shown = switch refusal {
        case .blocked: Notice(key: "error.30153", traceId: nil)
        case .conflict: Notice(key: "error.30151.auth_manage", traceId: nil)
        case let .unavailable(code): Notice(key: "error.\(code).auth_unavailable", traceId: nil)
        case nil: notice ?? Notice(key: "error.\(code)", traceId: nil)
        }
        return message(shown, texts)
    }

    func message(_ notice: Notice, _ texts: SearchTexts) -> String {
        PurchaseText(texts: texts).withTrace(notice.key, platform: platform, traceId: notice.traceId)
    }

    func start(_ config: AuthManagePageConfig) {
        guard step == .idle else { return }
        guard permitted(), config.controller.canPresentResult, config.controller.state.busyPlatform == nil,
              config.controller.state.confirmingPlatform == nil, !config.controller.state.rateLimited
        else { return finish(config, retry: rechecking) }
        step = rechecking ? .reloading : .reading
        observation = config.controller.$state.dropFirst().sink { [weak self, weak config] state in
            MainActor.assumeIsolated {
                guard let self, let config else { return }
                self.receive(state, config)
            }
        }
        config.controller.load()
    }

    /// 网页、外部平台已经拉起后由原授权管理执行器处理前后台。首次拉起之前失去许可则终止。
    func cancelBeforeLaunch(_ config: AuthManagePageConfig) {
        if step == .reading || step == .launching {
            finish(config)
        }
    }

    func cancel(_ config: AuthManagePageConfig) {
        if ended {
            if config.controller.canPresentResult {
                config.onBack()
            }
        } else {
            finish(config, retry: canRecheck)
        }
    }

    private func receive(_ state: AuthManageState, _ config: AuthManagePageConfig) {
        guard step != .ended, permitted() else { return finish(config, retry: canRecheck) }
        if let rejection = state.refusal {
            return finish(config, refusal: rejection)
        }
        if let toast = state.toast {
            return finish(config, retry: canRecheck && Self.canRetryVerification(toast.key),
                          notice: Notice(key: toast.key, traceId: toast.traceId))
        }
        if state.phase == .error, let key = state.errorKey {
            return finish(config, retry: canRecheck && Self.canRetryVerification(key),
                          notice: Notice(key: key, traceId: state.errorTraceId))
        }
        if state.rateLimited {
            return finish(config, retry: canRecheck, notice: Notice(key: "error.42901", traceId: nil))
        }
        if state.phase == .loading {
            observeReload(state)
            return
        }
        guard state.phase == .content, let row = state.rows.first(where: { $0.platform == platform }) else {
            return finish(config, retry: canRecheck)
        }
        guard !row.blocked else { return finish(config, refusal: .blocked) }
        handle(row, state: state, config: config)
    }

    private func handle(_ row: AuthManageRow, state: AuthManageState, config: AuthManagePageConfig) {
        switch step {
        case .reading:
            guard row.canAuthorize, state.busyPlatform == nil,
                  state.confirmingPlatform == nil else { return finish(config) }
            launch(config)
        case .launching, .authorizing, .binding, .external:
            observeAttempt(state, config)
        case .reloading:
            if state.busyPlatform == nil, state.confirmingPlatform == nil {
                // 平台记录可能延迟。只在用户主动再点且回查仍未绑定时才允许重新发起。
                if !row.authorized, row.canAuthorize, !initiated, carriesExternalAttempt {
                    launch(config)
                    return
                }
                finish(config, row: row.authorized ? row : nil, retry: !row.authorized && platform == "pdd")
            }
        case .idle, .ended:
            break
        }
    }

    private func observeReload(_ state: AuthManageState) {
        // 淘宝收到服务器的绑定成功后才会进入 refreshingBindings。单见 confirming 不能认定成功。
        if step == .binding, state.busyPlatform == platform, state.stage == .refreshingBindings {
            step = .reloading
        } else if step == .external, state.busyPlatform == nil {
            // 拼多多在实际交接到平台、回到本页后由授权管理发起列表更新。
            step = .reloading
        }
    }

    private func launch(_ config: AuthManagePageConfig) {
        initiated = true
        step = .launching
        // @Published 在 willSet 中通知；等列表写完再交给真实执行器，且只能消费一次。
        Task { @MainActor [weak self, weak config] in
            guard let self, let config, step == .launching else { return }
            guard permitted(), config.controller.canPresentResult, config.controller.state.busyPlatform == nil,
                  config.controller.state.confirmingPlatform == nil else { return finish(config) }
            config.controller.authorize(platform)
            if step == .launching {
                finish(config)
            }
        }
    }

    private func observeAttempt(_ state: AuthManageState, _ config: AuthManagePageConfig) {
        if platform == "pdd", state.externalPlatform == platform {
            step = .external
            return
        }
        if let busy = state.busyPlatform {
            guard busy == platform else { return finish(config) }
            if step == .launching {
                step = .authorizing
            }
            if state.confirmingPlatform == platform, platform == "taobao" {
                step = .binding
            } else if step == .binding, state.stage == .requestingAddress {
                // 30104：上一份凭证已被服务端退回，正在重新授权。新凭证交出之前没有结果可查。
                step = .authorizing
            }
        } else if step == .authorizing || step == .binding {
            // 成功会转入重新拉取；若只清掉 busy（例如取消），不把返回当作授权成功。
            Task { @MainActor [weak self, weak config] in
                guard let self, let config, step == .authorizing || step == .binding,
                      config.controller.state.busyPlatform == nil,
                      config.controller.state.confirmingPlatform == nil else { return }
                // 在后台到达的失败不写进 state.toast，从待提示里取。服务端已明确拒绝的不再当作结果未明。
                let delayed = config.controller.delayedNotice
                finish(config, retry: canRecheck && (delayed.map { Self.canRetryVerification($0.key) } ?? true),
                       notice: delayed.map { Notice(key: $0.key, traceId: $0.traceId) })
            }
        }
    }

    private func finish(_ config: AuthManagePageConfig, row: AuthManageRow? = nil, retry: Bool = false,
                        refusal: AuthorizationRefusal? = nil, notice: Notice? = nil) {
        guard step != .ended else { return }
        // 服务端已明确拒绝：结果是确定的，不必回查
        let rejected = step == .binding && (notice.map { !Self.canRetryVerification($0.key) } ?? false)
        // 回查已成功也可能恰好被盖住。到实际交付结果为止，都允许同一用户在原页主动再查。
        retryVerification = retry || (refusal == nil && !rejected && (row != nil || carriesExternalAttempt ||
                (canRecheck && !config.controller.canPresentResult)))
        step = .ended
        observation?.cancel()
        observation = nil
        guard permitted() else { return }
        // 失败先记下：在后台到达时不自动返回，等用户自己回到原分享页再说明原因。结果未明的同样要说明，回查资格另算。
        self.refusal = refusal
        self.notice = notice
        // 此刻被帮助页或后台覆盖就终止。迟到结果不可越过覆盖层，也不能在恢复前台时自动补跳。
        guard config.controller.canPresentResult else { return }
        Task { @MainActor [weak self, weak config] in
            guard let self, let config, permitted(), config.controller.canPresentResult else { return }
            confirmed = row
            if row != nil {
                retryVerification = false
            }
            config.onBack()
        }
    }

    private static func canRetryVerification(_ errorKey: String) -> Bool {
        if errorKey == AuthManageController.networkKey || errorKey == AuthManageController.genericKey {
            return true
        }
        guard errorKey.hasPrefix("error."), let code = Int(errorKey.dropFirst("error.".count)) else {
            return false
        }
        return code == 42901 || (50000...59999).contains(code)
    }
}

/// 真实 AuthManage 守卫成功后才进入。普通授权管理页不创建本视图，也不自动授权。
struct ShareAuthorizationProgress: View {
    let config: AuthManagePageConfig
    @ObservedObject var authorization: ShareAuthorizationReturn
    @Environment(\.scenePhase) private var scene

    var body: some View {
        VStack {
            if authorization.ended {
                Text(verbatim: authorization.reason(config.texts))
            } else {
                ProgressView {
                    Text(verbatim: config.texts.text(authorization.confirming ? "auth.confirming" : "state.loading"))
                }
                .accessibilityIdentifier("share.auth.progress")
            }
            Button { authorization.cancel(config) } label: {
                Text(verbatim: AppShareTexts().text("share.cancel"))
            }
            .buttonStyle(.bordered)
        }
        .task { authorization.start(config) }
        .onChange(of: scene) { phase in
            if phase != .active {
                authorization.cancelBeforeLaunch(config)
            }
        }
    }
}
