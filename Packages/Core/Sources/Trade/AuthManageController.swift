import Combine
import CouliNetwork
import Foundation
import TradeJump

/// 授权管理执行器（APP-06b；BR-ID-17 细则「授权管理页」、BR-ID-22，routes.json AuthManage）：
/// - 淘宝、拼多多以列表里的 active 判已授权；blocked 只给联系客服，其他未授权状态可点【去授权】。
/// - 只响应用户点击，不重放购买。淘宝按 auth_methods 优先级和许可走 TaobaoAuthFlow，每次绑定用新键。
/// - 拼多多只在前台执行 auth_jump（不上报 link_jump），回到前台重新读取状态（共性第 14、25 条）。
/// - auth-url 返回 30153 → 该行改为停用（只给联系客服）；30101 / 30102 auth_unavailable → 只提示；
/// - 不提供改绑、解绑；不显示任何账号名、昵称、头像或授权时间。
@MainActor
public final class AuthManageController: ObservableObject {
    static let group = "manage"

    @Published public internal(set) var state = AuthManageState()

    private let calls: TradeCalls
    private let confirmations: AuthManageConfirmations
    private let page = UUID()
    private var confirmationWatch: AnyCancellable?
    private let resultVisible: @MainActor (AuthManageController) -> Bool
    private let executor: TradeJumpExecutor
    private let ports: JumpPorts
    private let webCode: WebCodeAuthorizer
    private let baichuan: BaichuanAdapter
    private let keyGenerator: () -> String
    private let gate: TradeRetryGate
    private var left = false
    private var generation = 0
    /// 早于 30153 发出的列表不能恢复该平台的授权入口，下一次主动读取才接受服务器的新状态。
    private var blockedDuringLoad = Set<String>()
    /// 授权世代：每次点【去授权】加 1，离开时加 1（旧授权流程的结果只丢弃）。
    private var authGen = 0
    private var awaitingReturn: String?
    private var externalRead: AuthManageConfirmations.Attempt?
    private var foreground = true
    /// 用户点【去授权】发出的授权许可（进入后台即撤销，共性第 31 条）。
    private var authPermit = false
    /// 在途的淘宝授权流程（离页、作废时收它自己的授权会话；流程结束即为 nil）。
    private weak var authFlow: TaobaoAuthFlow?
    private var backgroundCount = 0
    var notices = AuthManageNotices()
    /// 页面构造时**一次**固定的请求归属（APP-08 iOS 第五次修复，APP-09 共性第 65 条）：加载、取授权地址、淘宝绑定与 30104 恢复都带着它
    /// 交网络层比较；之后换了账号 / 会话 / 环境的旧页面零发送（本地按不一致结束，显示网络错误），不把请求重新绑定到当前会话。nil = 不比较。
    private let ownership: RequestOwnership?
    /// 构造时的归属此刻仍是当前的（APP-08 iOS r3f NEW-04）：持有者给，只比较（会话世代、作废世代），不读令牌、不赋值。nil = 不比较。
    private let stillOwned: (@MainActor () -> Bool)?
    /// 已因会话变化作废（r3f NEW-04）：A 的授权状态已清空，之后的迟到响应零展示、零外跳，本页不再发请求（要重进）。
    public private(set) var revoked = false

    public init(
        api: TradeApi,
        executor: TradeJumpExecutor,
        ports: JumpPorts,
        webCode: WebCodeAuthorizer,
        baichuan: BaichuanAdapter,
        keyGenerator: @escaping () -> String = { UUID().uuidString.lowercased() },
        clock: @escaping () -> Int64 = { Int64(Date().timeIntervalSince1970 * 1000) },
        ownership: RequestOwnership? = nil,
        confirmations: AuthManageConfirmations = AuthManageConfirmations(),
        resultVisible: @escaping @MainActor (AuthManageController) -> Bool = { _ in true },
        stillOwned: (@MainActor () -> Bool)? = nil
    ) {
        self.ownership = ownership
        self.confirmations = confirmations
        self.resultVisible = resultVisible
        self.stillOwned = stillOwned
        calls = TradeCalls(api: api)
        self.executor = executor
        self.ports = ports
        self.webCode = webCode
        self.baichuan = baichuan
        self.keyGenerator = keyGenerator
        gate = TradeRetryGate(clock: clock)
        confirmationWatch = confirmations.observe(owner: ownership, page: page) { [weak self] platform, update in
            self?.confirmationChanged(platform, update)
        }
    }

    /// 结果出现时页面仍位于前台栈顶。用于约束授权完成后的返回操作，不能据此推断绑定成功。
    public var canPresentResult: Bool {
        foreground && !left && !revoked && resultVisible(self)
    }

    /// 加载（进入页面、【重试】、授权回来）。42901 禁用期间执行层直接拦下（不只靠按钮置灰）。
    public func load() {
        guard owned(), !left, !gate.active else { return }
        watchAttempt()
        generation += 1
        let gen = generation
        let jump = awaitingReturn == nil ? externalRead : nil
        blockedDuringLoad.removeAll()
        state.phase = .loading
        Task { @MainActor [weak self] in
            guard let self, !left, gen == generation, owned() else { return }
            let result = await calls.send(
                ApiCall(operationId: TradeOperations.listUnionBindings), group: Self.group, expected: ownership
            )
            // 结算前比较构造时的归属（r3f NEW-04）：换号后才回来的 A 的结果零展示
            guard !left, gen == generation, owned() else { return }
            defer {
                if state.stage == .refreshingBindings {
                    state.busyPlatform = nil
                }
            }
            let read = state.applyBindings(result, preserving: blockedDuringLoad)
            if case .failure = result {
                rateLimit(result)
            }
            if read, let jump, jump.id == externalRead?.id {
                finishExternalRead()
            }
        }
    }

    /// 用户点【去授权】。
    public func authorize(_ platform: String) {
        guard owned(), let row = state.rows.first(where: { $0.platform == platform }), !gate.active, !left,
              row.canAuthorize, state.phase == .content, state.busyPlatform == nil,
              !confirmations.isConfirming(owner: ownership, platform: platform)
        else { return }
        notices.begin()
        state.begin(platform, .requestingAddress)
        authPermit = true
        authGen += 1
        let gen = authGen
        let installed = ports.installed(platform)
        Task { @MainActor [weak self] in
            guard let self, alive(gen) else { return }
            let call = ApiCall(
                operationId: TradeOperations.getUnionAuthUrl, pathParams: ["platform": platform],
                query: "installed=" + installed
            )
            let result = await calls.send(call, group: Self.group, expected: ownership)
            guard alive(gen) else { return }
            switch result {
            case let .success(data, _, _):
                await run(platform, TJSON.parse(data) ?? [:], gen: gen)
            case .failure:
                failed(platform, result)
            default:
                done(Self.networkKey)
            }
        }
    }

    /// 授权流程仍属本次点击且本页归属仍是当前的（r3f NEW-04）：auth-url 成功响应、拼多多外跳、淘宝绑定 / 恢复的每一步都经它，
    /// 换号后不执行旧授权方案、不外跳。
    private func alive(_ gen: Int) -> Bool {
        !left && gen == authGen && owned()
    }

    /// 构造时的归属仍是当前的；不是就清空并作废本页（r3f NEW-04）。只比较。
    private func owned() -> Bool {
        guard !revoked else { return false }
        guard stillOwned?() ?? true else {
            revoke()
            return false
        }
        return true
    }

    /// 会话变化（持有者在会话版本变化时调用；回到前台、每次结算前也会自查，r3f NEW-04）：归属已不是当前的就清空并作废本页。
    public func sessionChanged() {
        _ = owned()
    }

    /// 清空 A 的授权状态并作废：世代加 1 丢弃在途加载与授权流程，收掉本页的授权会话，取消在途请求，撤销授权许可；页面显示需重进的错误态。
    private func revoke() {
        guard !revoked else { return }
        revoked = true
        notices.cancel()
        confirmationWatch?.cancel()
        generation += 1
        authGen += 1
        authPermit = false
        awaitingReturn = nil
        externalRead = nil
        gate.cancelTimer()
        authFlow?.cancelSession()
        calls.cancel()
        var cleared = AuthManageState()
        cleared.phase = .error
        cleared.errorKey = Self.networkKey
        state = cleared
    }

    private func run(_ platform: String, _ data: TradeObject, gen: Int) async {
        if let authJump = TJSON.object(data["auth_jump"]) {
            state.begin(platform, .waitingForCredential)
            await runAuthJump(platform, authJump, gen: gen)
            return
        }
        // 淘宝：含 30104 按 reason 的恢复（共性第 18 条）；本页发起的授权不重放任何 open
        let flow = TaobaoAuthFlow(
            calls: calls, group: Self.group, webCode: webCode, baichuan: baichuan, keyGenerator: keyGenerator,
            expected: ownership,
            alive: { [weak self] in self?.alive(gen) ?? false },
            installed: { [weak self] in self?.ports.installed($0) ?? TradeConstants.installedUnknown },
            launchAllowed: { [weak self] in self.map { $0.authPermit && $0.foreground } ?? false },
            relaunchAllowed: { [weak self] in self.map { $0.authPermit && $0.foreground } ?? false }
        )
        guard flow.pick(platform: platform, data: data) != nil else {
            // 本端执行不了下发的任何方式（下发的方式里没有 web_code 或缺 auth_url / state、百川不可用）
            done(Self.authFailedKey)
            return
        }
        connect(flow, platform: platform, gen: gen)
        authFlow = flow
        let outcome = await flow.run(platform: platform, initial: data)
        // 授权流程结束时本页已换号 / 离开 / 有新的点击（r3f NEW-04）：结果零展示
        guard alive(gen) else { return }
        switch outcome {
        case .bound:
            reloadBindings(platform)
        case .cancelled, .launchBlocked:
            notices.cancel()
            // 用户取消，或 auth-url 回来后首次拉起前被拦（D10-3931 ②）：不提示，按钮回到可点，不自动补拉
            state.busyPlatform = nil
        case .failed:
            done(Self.authFailedKey)
        case let .requestFailed(result):
            if case .failure = result {
                failed(platform, result)
            } else {
                done(Self.networkKey)
            }
        case .abandoned:
            break
        }
    }

    private func failed(_ platform: String, _ result: ApiResult) {
        guard case let .failure(rawCode, _, data, traceId, effect, _) = result else { return }
        let code = NonForcedUpdate.pageCode(code: rawCode, effect: effect)
        let fields = TJSON.parse(data) ?? [:]
        state.refusal = AuthorizationRefusal(code, data: fields)
        let outcome = OpenErrorAction.map(code: code, data: fields)
        rateLimit(result)
        if code == 30153 {
            blockAuthorization(platform)
            return
        }
        done(outcome.textKey ?? Self.genericKey, traceId: outcome.showTrace6 ? traceId : nil)
    }

    /// 回到前台：同页提交的结果只提示一次，拼多多外跳后按需重新读列表。
    public func onForeground() {
        foreground = true
        guard owned(), canPresentResult else { return }
        deliverPendingNotice()
        refreshIfVisible()
    }

    private func refreshIfVisible() {
        // 换号后返回（r3f NEW-04）：先比较归属，不是当前的就清空 A 的状态
        guard owned(), awaitingReturn != nil, !left, !gate.active, canPresentResult else { return }
        awaitingReturn = nil
        load()
    }

    /// 页面被盖住或 App 进入后台：授权跳转的续执行许可作废（共性第 25 条）。不收授权会话：系统授权页自己就可能使场景 inactive。
    public func onBackground() {
        foreground = false
        authPermit = false
        backgroundCount += 1
    }

    /// 页面出栈时收掉自己的系统会话和未提交步骤，已发出的绑定由同身份的确认记录继续结算。
    public func leave() {
        left = true
        notices.cancel()
        authGen += 1
        authPermit = false
        confirmationWatch?.cancel()
        authFlow?.cancelSession()
        gate.cancelTimer()
        calls.cancel(group: Self.group)
        // 真实外跳后未能确认就出栈，仍让同归属页面自行回查，绝不从外跳推断已授权。
        if externalRead != nil, owned() {
            finishExternalRead()
        }
    }

    private func finishExternalRead() {
        guard let jump = externalRead else { return }
        externalRead = nil
        confirmations.externalListRead(jump)
    }

    /// 42901：按 Retry-After（缺省 5 秒）禁用加载与授权，到期自动恢复（共性第 11 条）。
    private func rateLimit(_ result: ApiResult) {
        let millis = TradeResults.disableMillis(result)
        guard millis > 0 else { return }
        state.rateLimited = true
        gate.start(millis) { [weak self] in
            guard let self, !left else { return }
            state.rateLimited = false
            if awaitingReturn != nil, canPresentResult {
                onForeground()
            }
        }
    }
}

private extension AuthManageController {
    /// 拼多多：授权跳转（不上报 link_jump）。只在前台、仍属本次授权、用户许可仍有效时执行下一步（共性第 25、31 条）。
    func runAuthJump(_ platform: String, _ authJump: TradeObject, gen: Int) async {
        let backgrounds = backgroundCount
        let outcome = await executor.execute(
            plan: authJump, platform: platform, installed: ports.installed(platform), identity: nil,
            allowed: { [weak self] in self.map { $0.alive(gen) && $0.foreground && $0.authPermit } ?? false }
        )
        guard alive(gen) else { return }
        let opened = outcome.run.final == JumpTypes.finalOpened || outcome.run.final == JumpTypes.finalBrowser
        if opened || outcome.stopped {
            state.finishExternal(opened ? platform : nil)
            // 许可作废也可能使执行器停止，不能因此让其他页面重读。
            if opened {
                externalRead = .init(owner: ownership, platform: platform, source: page)
            }
            awaitingReturn = platform
            // 拉起的异步回调晚于回前台通知：已进过后台、此刻已在前台就立即刷新（共性第 38 条）
            if foreground, backgroundCount > backgrounds {
                onForeground()
            }
        } else {
            done(Self.authFailedKey)
        }
    }

    func connect(_ flow: TaobaoAuthFlow, platform: String, gen: Int) {
        flow.manageStage = { [weak self] stage in
            guard let self, alive(gen) else { return }
            state.begin(platform, stage)
        }
        flow.manageBind = { [weak self] call in
            guard let self, alive(gen) else { return nil }
            let attempt = AuthManageConfirmations.Attempt(owner: ownership, platform: platform, source: page)
            return await confirmations.submit(call, calls: calls, attempt: attempt) {
                self.alive(gen) && self.canPresentResult && self.authPermit
            }
        }
    }

    /// 绑定成功后只在本页可见时重读列表，最终状态以最新列表为准。
    func reloadBindings(_ platform: String) {
        notices.cancel()
        guard canPresentResult, !gate.active else {
            state.busyPlatform = nil
            awaitingReturn = platform
            return
        }
        awaitingReturn = nil
        state.begin(platform, .refreshingBindings)
        load()
    }

    func blockAuthorization(_ platform: String) {
        if awaitingReturn == platform {
            awaitingReturn = nil
        }
        blockedDuringLoad.insert(platform)
        state.rows = state.rows.map { $0.platform == platform ? $0.blockingAuthorization : $0 }
        state.busyPlatform = nil
    }

    /// 来源有许可时独占原流程。被覆盖页面不生成提示，也不能补拉授权地址。
    func confirmationChanged(_ platform: String, _ update: AuthManageConfirmations.Update) {
        guard !left, owned() else { return }
        if case .externalListRead = update {
            // 被覆盖时只合并为一次待刷新。接收者不登记外跳，读取列表不会把通知传回来源。
            awaitingReturn = awaitingReturn ?? platform
            refreshIfVisible()
            return
        }
        guard case let .finished(result) = update else {
            awaitConfirmation(platform)
            return
        }
        guard state.confirmingPlatform == platform else { return }
        switch result {
        case .unchanged:
            state.busyPlatform = nil
        case .blocked:
            blockAuthorization(platform)
        case .refresh:
            reloadBindings(platform)
        case .invalid:
            done(Self.authFailedKey)
        case let .rejected(error):
            failed(platform, error)
        case .transport:
            done(Self.networkKey)
        }
    }
}
