import Combine
import Config
import DesignSystem
import Foundation
import Generated
import Router
import Update

/// App 的强更检查接线（APP-02c；03 §4.1、§4.4，BR-ID-01）：`UpdateGate` 的结论 → Router 的 update 状态源
/// （`AppUpdate+Router.swift`）与界面（ForceUpdate 页、可关闭提示）。
///
/// - 检查时机：冷启动必查、回前台按间隔复查；只在「环境 settled 且已同意隐私政策」时发——同意前只允许请求协议文本与
///   /v1/config（BR-ID-11），基本模式不发 check（`GET /v1/app-versions/check` 不在匿名白名单）。冷启动时还不能查的，
///   等能查了（同意后）再补这次冷启动检查；离开基本模式后照常检查。
/// - 检查失败不拦用户自己的操作（Gate 保持上次已知结论或 unknown）。网络失败时不清除已有的强更要求。
/// - 10405 入口 `on10405` 给网络层（APP-03）调用：直接进 below_min。
/// - 【去更新】按 Gate 选店；一家都不行 → 强更页显示 `app_update.unavailable` 与【重试】；【重试】重新检查再选。
@MainActor
final class AppUpdate: ObservableObject {
    /// 界面要的东西。
    struct ViewState: Equatable {
        var status: UpdateStatus
        var showPrompt: Bool
        var targetVersion: String?
        /// 最近一次成功检查的结果（标题、更新内容）。
        var result: UpdateCheckResult?
        /// 强更页没有可去的商店：显示 `app_update.unavailable` 与【重试】，不给任何下载地址。
        var forceUnavailable: Bool
        /// 正在重试检查或打开商店（按钮防连点、显示进行中）。
        var working: Bool
    }

    @Published private(set) var ui: ViewState
    /// 可关闭提示点了【去更新】时的目标版本（R1-05）：同一目标版本本次运行不再弹，更高的 latest 照样再弹。
    /// 【暂不更新】不用它，直接由 Gate 按 latest 记录。
    @Published private(set) var promptGoneToStoreFor: String?
    /// 可关闭提示【去更新】时来源商店打不开：轻提示 `app_update.unavailable`（可选更新不改去别家，BR-ID-01）。
    @Published var toast: CouliToastMessage?

    /// 强更结论变化（状态、检查开始或结束）后调用（AppRouting：Router 状态源、ForceUpdate 进出、启动协调）。
    var onChange: (() -> Void)?
    /// 每次状态发布后收到当时的 `routerStatus`（AppNetwork 把它接到 ApiClient.updateStateChanged，APP-03a）。
    var statusObservers: [(UpdateCheckStatus) -> Void] = []

    let gate: UpdateGate
    private let checker: any UpdateChecker
    private let stores: any StoreAccess
    let clock: () -> Int64
    /// 本进程启动的时刻：冷启动检查还没能发出（隐私未决等）时，Router 的等待从这里起算。
    let launchedAt: Int64

    private(set) var coldStartIssued = false
    private(set) var canCheck = false
    private(set) var basicMode = false
    /// 生命周期检查（冷启动 / 回前台）发出的时刻。
    private(set) var checkStartedAt: Int64?
    private var requestInFlight = false
    /// 检查请求结束后要做的事（【去更新】/【重试】的再选店）；请求已在进行时排在这里，不另发。
    private var afterRequest: [(UpdateCheckOutcome) -> Void] = []
    /// 用户点了【去更新】但没有商店可去（或打开失败）；下一次检查有结果时清掉、重新核对。
    private var storeChoiceFailed = false

    init(gate: UpdateGate, checker: any UpdateChecker, stores: any StoreAccess,
         clock: @escaping () -> Int64) {
        self.gate = gate
        self.checker = checker
        self.stores = stores
        self.clock = clock
        let now = clock()
        launchedAt = now
        ui = Self.makeUI(gate: gate, now: now, storeChoiceFailed: false, working: false)
    }

    // MARK: - 本构建的组装

    /// 本构建的强更记录键：Release 读写 `AppNamespace.updateRecordKey`；Debug / Staging 的检查器是调试假数据，
    /// 结论写在另一把键（`DebugUpdateScenario.recordKey`），假结果不会进 Release 读取的那一把（编排者裁定）。
    static var recordKey: String {
        #if DEBUG
        DebugUpdateScenario.recordKey
        #else
        AppNamespace.updateRecordKey
        #endif
    }

    #if DEBUG
    static func makeChecker() -> any UpdateChecker {
        DebugUpdateChecker()
    }

    static func makeForBuild(defaults: UserDefaults = .standard) -> AppUpdate {
        assemble(checker: makeChecker(), stores: AppStoreAccess(), defaults: defaults)
    }
    #endif

    // MARK: - 检查时机

    /// 环境闸门或隐私结论变化（AppRouting 在通知 Router 之前调用）。
    func conditionsChanged(environmentSettled: Bool, consented: Bool, basicMode: Bool) {
        let couldCheck = canCheck
        canCheck = environmentSettled && consented
        self.basicMode = basicMode
        let now = clock()
        if canCheck, !coldStartIssued {
            coldStartIssued = true
            if gate.onColdStart(now: now) {
                startLifecycleCheck(now: now)
                return
            }
        } else if canCheck, !couldCheck, !lifecycleCheckInFlight, gate.onForeground(now: now) {
            // 离开基本模式（重新同意）后照常检查（BR-ID-11 细则「基本模式与强更检查」）。
            startLifecycleCheck(now: now)
            return
        }
        publish()
    }

    /// App 回到前台：距上一次成功检查超过间隔才查。生命周期检查已在途时什么都不做——不重置检查起点与 5 秒等待、
    /// 不另发请求（R2-02：反复切前后台不能把等待一再延后）。
    func enteredForeground() {
        guard canCheck, coldStartIssued, !lifecycleCheckInFlight else { return }
        let now = clock()
        if gate.onForeground(now: now) {
            startLifecycleCheck(now: now)
        }
    }

    /// 生命周期检查（冷启动 / 回前台）已发出、结果还没回来。
    private var lifecycleCheckInFlight: Bool {
        checkStartedAt != nil && gate.isChecking
    }

    private func startLifecycleCheck(now: Int64) {
        checkStartedAt = now
        publish()
        request()
    }

    /// 发一次检查请求（同一时刻只有一个）；结果交给 Gate。`then` 在结果投递后调用一次；
    /// 已有请求在进行时不另发，`then` 跟着那一次的结果。`then` 里不得再进检查入口（R1-04：检查器可能同步回调）。
    private func request(then: ((UpdateCheckOutcome) -> Void)? = nil) {
        if let then {
            afterRequest.append(then)
        }
        guard !requestInFlight else { return }
        requestInFlight = true
        checker.check { [weak self] outcome in
            guard let self else { return }
            requestInFlight = false
            let now = clock()
            switch outcome {
            case let .success(result):
                gate.apply(result: result, now: now)
                storeChoiceFailed = false
            case .failure:
                gate.applyFailure(now: now)
            }
            checkStartedAt = nil
            setWorking(false)
            publish()
            let waiting = afterRequest
            afterRequest = []
            for next in waiting {
                next(outcome)
            }
        }
    }

    /// 用户主动点了未知路由的更新按钮。复用在途检查，只按本次核实的推荐版本外跳。
    /// 返回、切换页面、撤回同意后不再打开商店。强更由 Router 接管，避免强更页与这里重复打开。
    func routeGoStore(isCurrent: @escaping @MainActor () -> Bool) {
        guard isCurrent(), !ui.working else { return }
        guard canCheck else {
            toast = CouliToastMessage(DefaultTexts.text("app_update.unavailable") ?? "", icon: .warning)
            return
        }
        setWorking(true)
        request { [weak self] outcome in
            guard let self, canCheck, isCurrent(), ui.status != .belowMin else { return }
            guard case .success = outcome, ui.status == .belowRecommended else {
                toast = CouliToastMessage(DefaultTexts.text("app_update.unavailable") ?? "", icon: .warning)
                return
            }
            promptGoStore()
        }
    }

    // MARK: - 强更页

    /// 【去更新】：按 Gate 选店并打开；一家都不行 → 显示「暂时无法更新」与【重试】。没有检查结果时先查一次再选，
    /// 这一次也失败（仍没有结果）就停在「暂时无法更新」，等用户再点【重试】（R1-04：一次点击最多一次检查，不自动重试）。
    func forceGoStore() {
        guard !ui.working else { return }
        guard let result = gate.lastResult else {
            checkThenPick()
            return
        }
        openStore(for: result)
    }

    /// 【重试】：重新调 check，再选一次（03 §4.1）。
    func retry() {
        guard !ui.working else { return }
        checkThenPick()
    }

    /// 查一次再选店。不能发检查时（基本模式）只按已有结果重新选；检查失败时按已有结果选，没有结果 → 「暂时无法更新」。
    /// 选店本身不会再发检查，所以同步回调的检查器也不会递归（R1-04）。
    private func checkThenPick() {
        guard canCheck else {
            pickAfterCheck()
            return
        }
        setWorking(true)
        request { [weak self] _ in
            self?.pickAfterCheck()
        }
    }

    private func pickAfterCheck() {
        guard ui.status == .belowMin else { return }
        guard let result = gate.lastResult else {
            storeChoiceFailed = true
            publish()
            return
        }
        storeChoiceFailed = false
        openStore(for: result)
    }

    private func openStore(for result: UpdateCheckResult) {
        let choice = gate.pickStore(result: result, now: clock(), canOpen: stores.canOpen)
        guard let key = choice.storeKey else {
            storeChoiceFailed = true
            publish()
            return
        }
        setWorking(true)
        stores.open(key) { [weak self] opened in
            guard let self else { return }
            setWorking(false)
            if !opened {
                // TODO(N-17): 打开失败接着看下一家（rule-gaps G08）；商店打开方式补齐前对照表全为 null，走不到这里。
                storeChoiceFailed = true
            }
            publish()
        }
    }

    // MARK: - 可关闭提示

    /// 可关闭提示：Gate 说要提示（「暂不更新」记的版本由 Gate 比较），且本次运行没有对同一目标版本点过【去更新】（R1-05）。
    var showsPrompt: Bool {
        guard ui.status == .belowRecommended, ui.showPrompt else { return false }
        guard let gone = promptGoneToStoreFor else { return true }
        guard let target = ui.targetVersion,
              let order = UpdateGate.compareVersions(a: target, b: gone) else { return false }
        return order > 0
    }

    /// 【暂不更新】：按提示时的 latest_version 记在本机（Gate），同一版本不再提示，更高版本再提示（R1-05）。
    func dismissPrompt() {
        gate.dismissPrompt(now: clock())
        publish()
    }

    /// 【去更新】：只看来源商店（读不到来源时看默认商店），打不开就轻提示，不改去别家（BR-ID-01）。
    /// 按目标版本临时关闭提示（本次运行同一版本不再弹，更高版本再弹，R1-05）。
    func promptGoStore() {
        promptGoneToStoreFor = ui.targetVersion
        guard let result = gate.lastResult else { return }
        let choice = gate.pickStore(result: result, now: clock(), canOpen: stores.canOpen)
        guard let key = choice.storeKey else {
            toast = CouliToastMessage(DefaultTexts.text("app_update.unavailable") ?? "", icon: .warning)
            return
        }
        stores.open(key) { [weak self] opened in
            if !opened {
                self?.toast = CouliToastMessage(DefaultTexts.text("app_update.unavailable") ?? "", icon: .warning)
            }
        }
    }

    #if DEBUG
    /// 调试面板切换场景后：当作一次冷启动重新检查（本次运行的提示关闭、选店失败一并复位）。
    func debugRecheck() {
        promptGoneToStoreFor = nil
        storeChoiceFailed = false
        guard canCheck else {
            publish()
            return
        }
        let now = clock()
        gate.onColdStart(now: now)
        startLifecycleCheck(now: now)
    }
    #endif

    // MARK: - 状态

    private func setWorking(_ working: Bool) {
        guard ui.working != working else { return }
        ui.working = working
    }

    private func publish() {
        let next = Self.makeUI(gate: gate, now: clock(), storeChoiceFailed: storeChoiceFailed, working: ui.working)
        if next != ui {
            ui = next
        }
        onChange?()
        if !statusObservers.isEmpty {
            let status = routerStatus
            for observer in statusObservers {
                observer(status)
            }
        }
    }

    private static func makeUI(gate: UpdateGate, now: Int64, storeChoiceFailed: Bool, working: Bool) -> ViewState {
        let state = gate.state(now: now)
        let result = gate.lastResult
        var unavailable = false
        if state.status == .belowMin {
            // 版本预检：一家已上架版本都不够时直接显示「暂时无法更新」，不先给一个点了也去不了的【去更新】。
            // 只核对版本（能力一律按能打开），能不能打开等用户点【去更新】时再查。
            let versionCheck = result.map { gate.pickStore(result: $0, now: now, canOpen: { _ in true }) }
            unavailable = storeChoiceFailed || (versionCheck?.unavailable ?? false)
        }
        return ViewState(
            status: state.status,
            showPrompt: state.showPrompt,
            targetVersion: state.targetVersion,
            result: result,
            forceUnavailable: unavailable,
            working: working
        )
    }
}

extension AppUpdate {
    // MARK: - 接口层拦截

    /// 网络层收到 10405（APP-03 调用）：直接进 below_min。强更页内容取最近一次成功的检查结果，没有时立即再查一次（03 §4.2）。
    /// 没带最低版本的（整体 10405 不带 min、登录拿到受限会话按「低于」处理的 markBelow）：服务端已判定强更，进闸门本身并落盘
    /// （`onServerForced`，APP-07 共性第 24 条）——网络层只把确需强更的 10405 送进来（ErrorActionMapper：本机不低于 min 的受限令牌先刷新）。
    func on10405(minSupported: String?) {
        guard let minSupported else {
            onServerForced()
            return
        }
        gate.on10405(minSupported: minSupported, now: clock())
        recheckIfNoResult()
        publish()
    }

    /// 服务端已判定强更（APP-07：parse 外层成功、结果行 error_code=10405；共性第 20、21、24 条）：强制进 ForceUpdate，不按缓存的最低版本
    /// 比较；落盘、跨进程保留，成功复查或本机升级后解除。
    func onServerForced() {
        gate.onServerForced(now: clock())
        recheckIfNoResult()
        publish()
    }

    /// 进入强更时没有最近一次成功检查结果（商店列表为空）：立即补查一次（03 §4.2，共性第 27 条修订：任何路径进入强更都这样），
    /// 有检查在途时复用它、不另发；不等用户点【重试】。
    private func recheckIfNoResult() {
        if gate.lastResult == nil, canCheck {
            request()
        }
    }
}

extension AppUpdate {
    static func makeDistribution(network: AppNetwork, config: AppConfig,
                                 defaults: UserDefaults = .standard) -> AppUpdate {
        let checker = NetworkUpdateChecker(client: network.client) { [weak config] in
            config?.store.value(key: "app_update")
        }
        let stores = AppStoreAccess(productID: AppStoreAccess.bundledProductID)
        let update = assemble(checker: checker, stores: stores, defaults: defaults)
        checker.retryAfterRegistration = { [weak update] in update?.enteredForeground() }
        network.onRegisteredForVersionCheck = { [weak checker] in checker?.deviceRegistered() }
        return update
    }

    private static func assemble(checker: any UpdateChecker, stores: AppStoreAccess,
                                 defaults: UserDefaults) -> AppUpdate {
        let gate = UpdateGate(
            store: UserDefaultsUpdateStore(defaults: defaults, key: recordKey),
            clock: PendingActionStore.wallClockMillis,
            appVersion: AppRouting.appVersion,
            platform: AppStoreAccess.platform,
            channel: AppStoreAccess.channel,
            installSource: stores.installSource
        )
        return AppUpdate(gate: gate, checker: checker, stores: stores, clock: PendingActionStore.wallClockMillis)
    }
}
