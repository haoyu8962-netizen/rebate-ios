import Combine
import CouliNetwork
import DesignSystem
import Foundation
import Login
import MeCore
import Router

/// BR-INV-03 登录后可选步骤。只留在内存，不把第三方新号的待绑定码、错误或登录标记写入待办。
@MainActor
final class RegistrationInvite {
    let owner: MeIdentity
    let generation: UInt64
    let root: UUID
    let source: [UUID]
    let navigation: Int
    let message: String?
    let code: String?
    var page: UUID?
    var profileWatch: AnyCancellable?
    var timeout: Task<Void, Never>?

    init(me: AppMe, generation: UInt64, message: String?, code: String?) {
        owner = me.currentIdentity
        self.generation = generation
        root = me.router.tabRoot.id
        source = me.router.path.map(\.id)
        navigation = me.userNavigations
        self.message = message
        self.code = code
    }

    func atSource(_ me: AppMe) -> Bool {
        root == me.router.tabRoot.id && source == me.router.path.map(\.id)
    }

    func stopReading() {
        profileWatch = nil
        timeout?.cancel()
        timeout = nil
    }
}

extension AppMe {
    func wireRegistrationInvite(_ login: AppLogin) {
        login.appConfig = config
        login.previousMethod = { [weak self] in
            guard let self, privacy.routerPrivacy == .consented else { return nil }
            return local.lastLoginMethod?.rawValue
        }
        login.service.onLoginMethod = { [weak self] generation, raw in
            guard let self, privacy.routerPrivacy == .consented, client.sessionGeneration == generation,
                  sessionScope() == "full", let method = MeLocalStore.LoginMethod(rawValue: raw) else { return }
            local.rememberLoginMethod(method)
        }
        login.service.onNewPhoneAccount = { [weak self] generation, reason, delay in
            _ = self?.prepareRegistrationInvite(generation, error: reason, retryAfter: delay)
        }
        login.offerAfterBind = { [weak self, weak login] generation in
            self?.prepareRegistrationInvite(generation, code: login?.pendingInvite.peek()) == true
        }
    }

    /// 新号成功时先暂缓待办，再让登录流程关闭原页。购买触发的登录不会暂缓。
    private func prepareRegistrationInvite(_ generation: UInt64, error: Int? = nil,
                                           retryAfter: Int64? = nil, code: String? = nil) -> Bool {
        guard client.sessionGeneration == generation, sceneActive, privacy.routerPrivacy == .consented,
              !routing.mustShowForceUpdate, sessionScope() == "full", let login else { return false }
        let failure = error.map(inviteFailureMessage)
        let bypass = login.purchaseLogin || error == 30408
        let root = router.tabRoot.id
        let source = router.path.filter { $0.route != RoutePolicy.login }.map(\.id)
        if !bypass {
            router.holdPending(session: generation)
        }
        Task { @MainActor [weak self] in
            guard let self, client.sessionGeneration == generation else { return }
            syncIdentity()
            guard currentIdentity.member, currentIdentity.request?.generation == generation,
                  sceneActive, !routing.mustShowForceUpdate, isCurrent(currentIdentity), sessionScope() == "full" else {
                if !bypass {
                    router.dropPendingHold(session: generation)
                }
                return
            }
            if error == 42901 {
                inviteBindGate.start(retryAfter ?? ErrorActionMapper.defaultRetryAfterMillis)
            }
            if bypass {
                if let failure {
                    login.toast = CouliToastMessage(failure, icon: .warning)
                }
                return
            }
            guard root == router.tabRoot.id, source == router.path.map(\.id), router.pendingHeld else {
                router.dropPendingHold(session: generation)
                return
            }
            let step = RegistrationInvite(me: self, generation: generation, message: failure, code: code)
            registrationInvite = step
            readRegistrationProfile(step)
        }
        return !bypass
    }

    private func inviteFailureMessage(_ code: Int) -> String {
        let texts = AppShareTexts()
        let reason = texts.text("error.\(code)")
        return texts.format("invite.auto_bind_failed", ["reason": reason.isEmpty ? texts.text("error.50001") : reason])
    }

    /// 复用会话的 getMe 和读取限流。读取失败或超时不阻塞登录，不假设用户有资格。
    private func readRegistrationProfile(_ step: RegistrationInvite) {
        let repo = deps.repo
        if repo.inFlight == 0, repo.me(of: step.owner) == nil {
            ensurePromotionStatus()
        }
        guard repo.inFlight != 0 else {
            offerRegistrationInvite(step, fresh: repo.state.error == nil)
            return
        }
        let version = repo.state.version
        step.profileWatch = repo.$state.dropFirst().sink { [weak self, weak step] state in
            guard let step, state.identity == step.owner,
                  state.version > version || state.phase == .idle else { return }
            // Published 发出时新快照尚未赋值，下一次主线程再用真实快照核对用户与截止时间。
            Task { @MainActor [weak self, weak step] in
                guard let step else { return }
                self?.offerRegistrationInvite(step, fresh: state.phase == .content && state.error == nil)
            }
        }
        step.timeout = Task { @MainActor [weak self, weak step] in
            do { try await Task.sleep(nanoseconds: Self.registrationProfileWaitNanos) } catch { return }
            guard let step else { return }
            self?.offerRegistrationInvite(step, fresh: false)
        }
    }

    /// 正式包固定等 5 秒；只有调试包能由测试启动参数调长。
    private static var registrationProfileWaitNanos: UInt64 {
        #if DEBUG
        return DebugRegistrationProfileWait.nanoseconds()
        #else
        return 5_000_000_000
        #endif
    }

    private func offerRegistrationInvite(_ step: RegistrationInvite, fresh: Bool) {
        guard registrationInvite === step, step.page == nil else { return }
        step.stopReading()
        guard sceneActive, !routing.mustShowForceUpdate, step.navigation == userNavigations, step.atSource(self),
              isCurrent(step.owner), sessionScope() == "full", router.pendingHeld else {
            cancelRegistrationInvite()
            return
        }
        if fresh, let profile = deps.repo.me(of: step.owner), profile.userId == step.owner.account,
           profile.riskState == "normal", availableRoutes().contains("InviteBackfill") {
            let request = RouteRequest(route: "InviteBackfill", values: ["source": .string("login")], from: .inApp)
            let decision = router.open(request)
            if decision.kind == .open, let page = router.path.last, page.route == "InviteBackfill", !page.readonly {
                step.page = page.id
                if let code = step.code, inviteDecision(code).kindRaw == InviteLinkDecision.inviteBackfill {
                    invitePrefills[page.id] = InvitePrefill(owner: step.owner, code: code)
                }
                return
            }
        }
        if let message = step.message {
            login?.toast = CouliToastMessage(message, icon: .warning)
        }
        finishRegistrationInvite(step)
    }

    /// 点击跳过、绑定成功和侧滑返回统一在同步出栈时清理，等 Router 发布完毕再恢复原待办。
    func registrationPathChanged(_ path: [RouteDestination]) {
        guard let step = registrationInvite, let page = step.page,
              !path.contains(where: { $0.id == page }) else { return }
        // 出栈后保留实例编号到下一轮，防止同一轮排队的资料回包再次推入。
        Task { @MainActor [weak self] in self?.finishRegistrationInvite(step) }
    }

    private func finishRegistrationInvite(_ step: RegistrationInvite) {
        guard registrationInvite === step else { return }
        registrationInvite = nil
        step.stopReading()
        guard sceneActive, step.atSource(self), isCurrent(step.owner), !routing.mustShowForceUpdate,
              router.pendingHeld else {
            router.dropPendingHold(session: step.generation)
            return
        }
        router.releasePendingHold(.optionalStepFinished, session: step.generation)
    }

    func cancelRegistrationInvite() {
        guard let step = registrationInvite else { return }
        step.stopReading()
        registrationInvite = nil
        router.dropPendingHold(session: step.generation)
    }
}
