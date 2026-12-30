import Combine
import Config
import Foundation
import Privacy
import Router

/// 包内协议副本的版本（BR-ID-11 细则「包内协议副本」、BR-ID-12：整数版本号）。
/// 与包内实际文档绑定。正式文档导入与完整性校验见 tools/launch/agreements.py。
enum BundledLegal {
    static func store(defaults: UserDefaults = .standard) -> UserDefaultsPrivacyStore {
        let bundle = BundledAgreements.current
        let context: UserDefaultsPrivacyStore.DocumentContext = bundle?.status == .published
            ? .published : .review(bundle?.draftEdition ?? 0)
        return UserDefaultsPrivacyStore(defaults: defaults, context: context)
    }

    static let privacyPolicyVersion = BundledAgreements.current?.document(type: "privacy")
        .map { String($0.version) } ?? "1"
}

/// App 侧的隐私闸门：持有 Core 的 `PrivacyGate`，把状态发布给界面，结论变化时通知路由接线。
///
/// - 冷启动：`coldStart` 后，已同意当前版本的立即走 `onConsented`（初始化入口，03 §4.1）。
/// - 同意：先由 `PrivacyGate.agree` 落本地，再调 `onConsented`。
/// - 撤回同意（BR-ID-13）：清理入口接 `PrivacyWithdrawalCleanup`（APP-01 清理器注册表形式）。页面在 APP-12。
@MainActor
final class PrivacyController: ObservableObject {
    @Published private(set) var state: PrivacyGateState

    /// 用户在弹窗或隐私中心做了什么（AppRouting 据此通知 Router）。
    enum Action: Equatable {
        case agree
        case disagree
        case stillDisagree
        case requestFullFunction
        case withdraw
    }

    /// 结论或弹窗阶段变化后调用（AppRouting 接到 Router.privacyChanged 与启动协调）。
    var onChange: (() -> Void)?
    /// 每次用户操作后调用（在 `onChange` 之后；状态没变也会调用）。
    var onAction: ((Action) -> Void)?
    /// 结论或弹窗阶段变化后调用（在 `onChange` 之后；AppTracker 据此清队列、停采集，APP-03b）。
    private var stateObservers: [(PrivacyGateState) -> Void] = []

    let agreements: AgreementLibrary?
    let renewal = PrivacyRenewal()
    let carrierLogin = CarrierLoginRuntime()
    private var credentialAccess: ((Bool) -> Void)?
    private let gate: PrivacyGate
    private let clock: () -> Int64
    private let store: any PrivacyStore
    private(set) var firstLaunchPermit = ConsentReportPermit()

    /// - Parameters:
    ///   - deviceRetryHeld: 现在不能提前补设备注册（上一次注册被 42901 限流，BR-ID-11）。
    ///   - networkRecovery: 网络恢复监听（BR-ID-11），由闸门在第一次注册失败后启动、撤回同意时停止。
    ///   - pushStart: 推送初始化步骤（APP-12 G17：只启动 PushTokenSource，Release 为空操作）；不改初始化顺序。
    init(
        store: any PrivacyStore = BundledLegal.store(),
        agreements: AgreementLibrary? = nil,
        clock: @escaping () -> Int64 = PendingActionStore.wallClockMillis,
        bundledPolicyVersion: String = BundledLegal.privacyPolicyVersion,
        withdrawalRunner: WithdrawalCleanupRunner = PrivacyWithdrawalCleanup.runner,
        deviceRegistration: ((@escaping (Bool) -> Void) -> Void)? = nil,
        deviceRetryHeld: @escaping () -> Bool = { false },
        networkRecovery: any NetworkRecoveryMonitoring = NetworkRecoveryMonitor(),
        pushStart: @escaping @MainActor () -> Void = {}
    ) {
        self.clock = clock
        self.store = store
        self.agreements = agreements
        let current = agreements?.versions
        gate = PrivacyGate(
            store: store, clock: clock,
            bundledPolicyVersion: current.map { String($0.privacy) } ?? bundledPolicyVersion,
            bundledAgreementVersion: current.map { String($0.agreement) }
        )
        // 撤回记录写不进去时（F-ALL-05）闸门与清理执行器共用同一个内存标记：立即按基本模式、凭据不可读，持续重试写入。
        gate.withdrawalWriteGuard = withdrawalRunner.writeGuard
        gate.withdrawalCleanup = {
            MainActor.assumeIsolated {
                // 清理失败时保留「待清理」标记，下次启动重试（WithdrawalCleanupRunner）。
                _ = withdrawalRunner.run()
            }
        }
        // 屏障先于标记（APP-08 iOS r3h NEW-05）：闸门每次写待清理标记、未落盘标记之前，同步竖起网络与设备的禁读屏障。
        gate.raiseWithdrawalReadBarriers = {
            MainActor.assumeIsolated { withdrawalRunner.raiseReadBarriers() }
        }
        Self.registerInitSteps(on: gate, pushStart: pushStart, carrier: carrierLogin)
        if let deviceRegistration {
            // 设备注册（APP-03b，AppNetwork.registerDevice → DeviceRegistry）：异步完成，失败按闸门的退避重试。
            gate.registerDeviceRegistration(deviceRegistration)
        }
        gate.deviceRetryHeld = deviceRetryHeld
        gate.networkRecovery = networkRecovery
        let now = clock()
        gate.coldStart(now: now)
        state = gate.state(now: now)
        gate.onConsented(now: now)
    }

    /// 唯一的初始化入口登记处：顺序由 `PrivacyInitStep.order` 决定（设备注册 → 推送 → 联盟 → 崩溃 → 微信 → 号码认证）。
    /// SDK 的初始化只能在已登记的同意步骤中触发。
    private static func registerInitSteps(on gate: PrivacyGate, pushStart: @escaping @MainActor () -> Void,
                                          carrier: CarrierLoginRuntime) {
        // 设备注册（POST /v1/devices）由 init 的 deviceRegistration 登记（APP-03b，异步，失败按退避重试）；
        // 没有接线时（单测）是空步骤。
        // 设备注册成功后 AppNetwork 补报首启同意，client_at 沿用实际点击时间。
        gate.registerInitStep(name: PrivacyInitStep.deviceRegister) {}
        // APP-12（G17）：推送步骤只启动 PushTokenSource（Release 为空操作；Debug 假来源此后才给测试令牌）。
        // TODO(N-33): MobPush 初始化与隐私授权接口（03 §3.5）随 SDK 接入任务，AppKey 等未提供。
        gate.registerInitStep(name: PrivacyInitStep.push) {
            MainActor.assumeIsolated { pushStart() }
        }
        // APP-06b：百川等联盟 SDK（03 §3.5）。本包没有 SDK（不可用实现，AppKey 占位，TODO(N-28)）：初始化失败即 phase=startup
        // 上报 sdk_init_failed（BR-ATTR-27 淘宝行），下一次 sdk 步骤前重试 1 次。
        gate.registerInitStep(name: PrivacyInitStep.union) {
            MainActor.assumeIsolated { AppTradeStartup.shared.unionInitStep() }
        }
        // TODO(APP-崩溃任务): Sentry（境内自建服务端，03 §3.5）。
        gate.registerInitStep(name: PrivacyInitStep.crash) {}
        // TODO(APP-05): 微信 OpenSDK（03 §3.5）。
        gate.registerInitStep(name: PrivacyInitStep.wechat) {}
        gate.registerInitStep(name: PrivacyInitStep.carrier) {
            MainActor.assumeIsolated { carrier.consented() }
        }
    }

    // MARK: - 状态

    /// 给 Router 的隐私状态（EntryGuard）。
    var routerPrivacy: PrivacyState {
        switch state.decision {
        case .consented: .consented
        case .basicMode: .basicMode
        case .notDecided: .notDecided
        }
    }

    /// 首启弹窗或二次说明正在显示。
    var isPrompting: Bool {
        state.mustPrompt
    }

    // MARK: - 操作

    func agree() {
        let now = clock()
        agreements?.pin(for: .launch)
        let versions = agreements?.versions.map { ConsentVersions(privacy: $0.privacy, agreement: $0.agreement) }
        gate.agree(now: now, displayed: versions)
        agreements?.unpin(.launch)
        gate.onConsented(now: now)
        publish(.agree)
    }

    func disagree() {
        gate.disagree(now: clock())
        publish(.disagree)
    }

    func stillDisagree() {
        gate.stillDisagree(now: clock())
        agreements?.unpin(.launch)
        publish(.stillDisagree)
    }

    /// 基本模式点【开启完整功能】或需要同意的功能。
    func requestFullFunction() {
        gate.requestFullFunction(now: clock())
        publish(.requestFullFunction)
    }

    /// 切换环境后重新注册设备（AppNetwork 在环境变化时调用；只在本同意周期已初始化时生效）。
    func restartDeviceRegistration() {
        gate.restartDeviceRegistration()
    }

    /// 点登录 / 获取验证码时设备还没注册、请求没发出（AppNetwork 通知）：退避等待期间提前补一次注册（BR-ID-11）。
    func loginDeviceMissing() {
        gate.retryDeviceRegistrationEarly(.loginTap)
    }

    /// 在新结论通知界面和业务模块前，同步切换网络层对本地身份的读取权限。
    func bindCredentialAccess(_ update: @escaping (Bool) -> Void) {
        credentialAccess = update
        update(state.decision == .consented)
    }

    /// 登记结论变化的观察者：立即收到一次当前状态，之后每次变化都收到。
    func observeState(_ observer: @escaping (PrivacyGateState) -> Void) {
        stateObservers.append(observer)
        observer(state)
    }

    /// 本机已同意的隐私政策版本（撤回记录的 version，APP-12 H12）；没有或不是整数为 nil。
    var consentedVersion: Int? {
        store.consentedVersion.flatMap { Int($0) }
    }

    /// 只取真实同意且无需再次弹窗的记录。清理期间及先前版本没有待报标记的记录不补报。
    var pendingFirstConsent: FirstLaunchConsent? {
        guard store.firstLaunchPending, routerPrivacy == .consented, !state.mustPrompt,
              !store.withdrawalCleanupPending, let version = consentedVersion,
              let at = store.consentedAtMillis, version > 0, version <= Int(Int32.max), at > 0 else { return nil }
        return FirstLaunchConsent(version: version, at: at)
    }

    func cancelFirstConsent() {
        firstLaunchPermit.invalidate()
        firstLaunchPermit = ConsentReportPermit()
        consumeFirstConsent()
    }

    func consumeFirstConsent() {
        store.firstLaunchPending = false
    }

    func restoreIfUnsent(_ record: FirstLaunchConsent) {
        guard routerPrivacy == .consented, !state.mustPrompt, store.consentedAtMillis == record.at,
              consentedVersion == record.version, !store.withdrawalCleanupPending else { return }
        store.firstLaunchPending = true
    }

    /// 隐私中心【撤回同意】（APP-12 经应用级协调器 AppMe.withdrawConsent 调用）。
    func renewalRecord(version: Int) -> FirstLaunchConsent {
        FirstLaunchConsent(version: version, at: clock())
    }

    func acceptRenewal(record: FirstLaunchConsent, versions: ConsentVersions) -> Bool {
        guard record.at > 0, String(record.version) == versions.privacy,
              gate.acceptedRenewal(now: record.at, displayed: versions) else { return false }
        cancelFirstConsent()
        return true
    }

    func declineRenewal() {
        cancelFirstConsent()
        gate.declinedRenewal()
        publish(.stillDisagree)
    }

    func withdraw() {
        renewal.invalidate()
        agreements?.unpin(.launch)
        cancelFirstConsent()
        gate.withdraw(now: clock())
        publish(.withdraw)
    }

    private func publish(_ action: Action) {
        let next = gate.state(now: clock())
        if next != state {
            if next.decision != state.decision {
                if next.decision != .consented {
                    carrierLogin.withdraw()
                }
                credentialAccess?(next.decision == .consented)
            }
            state = next
            onChange?()
            for observer in stateObservers {
                observer(next)
            }
        }
        onAction?(action)
    }
}
