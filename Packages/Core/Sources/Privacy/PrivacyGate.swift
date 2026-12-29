import Foundation

// 隐私首启闸门（03 §4.1，BR-ID-11、BR-ID-12、BR-ID-13；APP-02b）。
// 本文件是第三方 SDK 初始化的唯一入口：只有 `PrivacyGate.onConsented(now:)` 会调用已登记的初始化步骤
// （SwiftLint 规则 sdk_init_only_in_privacy_gate 只放行名为 PrivacyGate.swift 的文件）。
// 向量：specs/privacy-gate-vectors.json；规则空白见 couli-runs/NATIVE/APP-02b/rule-gaps.md，按保守做法处理并标 TODO。

/// 隐私闸门结论。
public enum PrivacyDecision: String, Sendable, CaseIterable {
    case notDecided = "not_decided"
    case consented
    case basicMode = "basic_mode"
}

/// 当前要显示的弹窗。
public enum PrivacyPromptStage: String, Sendable, CaseIterable {
    case none
    /// 首启弹窗（摘要 + 协议链接，【同意】【不同意】）。
    case first
    /// 二次说明（【同意】【仍不同意】；iOS 不给退出按钮）。
    case second
}

/// 闸门状态快照。
public struct PrivacyGateState: Sendable, Equatable {
    /// 当前生效的结论。重新提示期间：基本模式用户点【开启完整功能】时仍是 basic_mode（还在基本模式里浏览）；
    /// 已同意的版本低于包内版本时是 not_decided（旧同意不再作数，下一次冷启动重新走首启闸门，BR-ID-12）。
    public let decision: PrivacyDecision
    public let mustPrompt: Bool
    public let promptStage: PrivacyPromptStage

    public init(decision: PrivacyDecision, promptStage: PrivacyPromptStage) {
        self.decision = decision
        self.promptStage = promptStage
        mustPrompt = promptStage != .none
    }

    public var decisionRaw: String {
        decision.rawValue
    }

    public var promptStageRaw: String {
        promptStage.rawValue
    }
}

/// 初始化步骤名（03 §4.1、BR-ID-11 的固定顺序）。
public enum PrivacyInitStep {
    public static let deviceRegister = "device_register"
    public static let push = "push"
    public static let union = "union"
    public static let crash = "crash"
    public static let wechat = "wechat"
    public static let carrier = "carrier"

    /// 执行顺序：设备注册 → 推送 → 联盟 → 崩溃 → 微信 → 号码认证。
    public static let order = [deviceRegister, push, union, crash, wechat, carrier]
}

/// 隐私首启闸门：状态迁移、版本比对、撤回同意、同意后的初始化（唯一入口）。
///
/// 不是线程安全的：生产代码只在主线程使用（App 的 `PrivacyController` 是 @MainActor，调度器回到主队列）。
public final class PrivacyGate {
    /// 设备注册首次重试的等待（毫秒），之后每次翻倍。
    public static let retryBaseMillis: Int64 = 1000
    /// 设备注册重试等待的上限（毫秒）。
    public static let retryCapMillis: Int64 = 60000

    public var retryScheduler: any RetryScheduler
    /// 撤回同意时的本地清理入口（令牌、device_id、install_secret）。
    /// 生产接 `PrivacyWithdrawalCleanup.registry`（APP-01 清理器注册表的形式，见 PrivacyWithdrawal.swift）。
    public var withdrawalCleanup: () -> Void
    /// 拒绝新版后同步停用本轮服务，不做撤回同意时的账户清理。
    public var onRenewalDeclined: (() -> Void)?
    /// 撤回禁读屏障（r3h NEW-05）：写待清理 / 未落盘标记之前同步调用（App 接 `WithdrawalCleanupRunner.raiseReadBarriers`）。
    public var raiseWithdrawalReadBarriers: () -> Void = {}
    /// 撤回记录未落盘的内存标记（与 `WithdrawalCleanupRunner.writeGuard` 共用同一个实例）。
    public var withdrawalWriteGuard = WithdrawalWriteGuard()
    /// 现在不能提前补设备注册（上一次注册返回 42901，照原退避等；BR-ID-11）。App 接 `DeviceRegistry.rateLimited`。
    public var deviceRetryHeld: () -> Bool = { false }
    /// 网络恢复监听（BR-ID-11）：第一次注册失败、开始等待时才启动，撤回同意时停止。
    public var networkRecovery: (any NetworkRecoveryMonitoring)?

    private let store: any PrivacyStore
    private let clock: () -> Int64
    private let bundledPolicyVersion: String
    private let bundledAgreementVersion: String?
    /// 当前弹窗（只在内存；冷启动时由 `coldStart` 按存储重新算出）。
    private var stage: PrivacyPromptStage
    private var steps: [String: () throws -> Void] = [:]
    /// 异步设备注册步骤（取代同名同步步骤）与尝试链代次（重新发起时 +1，旧链的重试作废）。
    private var deviceRegistration: ((@escaping (Bool) -> Void) -> Void)?
    private var deviceChain: UInt64 = 0
    /// 当前这段退避等待（BR-ID-11，见 PrivacyGate+DeviceRetry.swift）；没有在等为 nil。
    var deviceWait: DeviceRetryWait?
    /// 本次同意周期是否已发起过初始化。
    private var initStarted = false
    /// 同意周期代次：撤回同意时递增，旧周期排着的设备注册重试据此作废。
    private var cycle: UInt64 = 0

    public init(
        store: any PrivacyStore, clock: @escaping () -> Int64, bundledPolicyVersion: String,
        bundledAgreementVersion: String? = nil
    ) {
        self.store = store
        self.clock = clock
        self.bundledPolicyVersion = bundledPolicyVersion
        self.bundledAgreementVersion = bundledAgreementVersion
        retryScheduler = MainQueueRetryScheduler()
        withdrawalCleanup = {}
        stage = .none
        forceBasicModeIfCleanupPending()
        stage = initialStage()
    }

    // MARK: - 状态

    public func state(now _: Int64) -> PrivacyGateState {
        PrivacyGateState(decision: effectiveDecision, promptStage: stage)
    }

    /// 冷启动：按存储与包内版本决定要不要弹首启弹窗。
    /// - 未决 → first；
    /// - 已同意且版本不低于包内版本 → 不弹；版本更低（或记录缺版本、版本串不是整数）→ first（BR-ID-12）；
    /// - 基本模式 → 不弹，政策版本升级也不自动弹（BR-ID-11）。
    /// - 撤回清理未完成（待清理标记在）→ 强制按基本模式处理（再写一次撤回记录，同意记录一并清掉），不弹。
    public func coldStart(now _: Int64) {
        forceBasicModeIfCleanupPending()
        stage = initialStage()
    }

    // MARK: - 用户操作

    /// 首启弹窗或二次说明里点【同意】：先把同意落本地（版本 = 本次展示的副本，时间 = 点击时间），再由调用方调 `onConsented`。
    /// TODO(rule-gaps): 没有弹窗时的【同意】规则未定义，按忽略处理（不凭空记同意）。
    /// 撤回清理还没完成（待清理标记在）时，先重试清理；仍没清干净就不记同意、留在基本模式（第 2 轮评审 R2-01：
    /// 标记在期间不放行完整功能、不初始化、不读凭据）。TODO(rule-gaps): 此时给用户的提示文案未定义，由 APP-12 补。
    public func agree(now: Int64, displayed: ConsentVersions? = nil) {
        guard stage != .none else { return }
        // 撤回记录还没落盘（F-ALL-05）：先补写；仍写不进去就不记同意、留在基本模式。
        if withdrawalWriteGuard.isUnpersisted {
            guard persistWithdrawal() else {
                stage = .none
                return
            }
        }
        if store.withdrawalCleanupPending {
            withdrawalCleanup()
            guard !store.withdrawalCleanupPending else {
                stage = .none
                return
            }
        }
        if let displayed, !allows(displayed) {
            return
        }
        store.commitConsent(
            version: displayed?.privacy ?? bundledPolicyVersion,
            agreement: displayed?.agreement ?? bundledAgreementVersion,
            atMillis: now, pending: true
        )
        stage = .none
    }

    /// 首启弹窗点【不同意】：进二次说明（只展示 1 次）。
    public func disagree(now _: Int64) {
        guard stage == .first else { return }
        stage = .second
    }

    /// 二次说明点【仍不同意】：进入并保存基本模式。拒绝新版政策不是撤回同意：不清令牌（BR-ID-12 细则示例）。
    public func stillDisagree(now _: Int64) {
        guard stage == .second else { return }
        enterBasicMode()
        stage = .none
    }

    /// 基本模式点【开启完整功能】或任何需要同意的功能：弹首启弹窗（BR-ID-02、BR-ID-11）。已同意当前版本时无事可做。
    public func requestFullFunction(now _: Int64) {
        guard effectiveDecision != .consented else { return }
        stage = .first
    }

    /// 隐私中心【撤回同意】（BR-ID-13）：清本地令牌、device_id、install_secret，然后进入并保存基本模式。
    /// 撤回后再同意算新的同意周期：会重新发起初始化（device_id 已清，需要重新注册设备）。
    /// TODO(rule-gaps): 服务端撤回记录（POST /v1/consents accepted=false）与在途请求取消由 APP-03 / APP-12 接入；
    /// SDK 无法在进程内反初始化，再次同意时各步骤须自行保证重复调用安全（各 SDK 接入任务）。
    /// 中断安全（第 2 轮评审）：先在一次持久化写入里落「基本模式 + 清除同意记录 + 待清理标记」，再清凭据；
    /// 清理成功只删标记（`WithdrawalCleanupRunner`）。任何时刻中断，下次冷启动都是基本模式且会重试清理。
    /// 撤回记录写入失败不吞掉（F-ALL-05）：内存里立即按基本模式、不放行，凭据不可读，并按 1s、2s、4s…上限 60s 持续重试写入，
    /// 落盘成功后再跑一次清理（清干净才删待清理标记）。
    public func withdraw(now _: Int64) {
        raiseWithdrawalReadBarriers() // 屏障先于标记（r3h NEW-05）：先竖网络与设备的禁读屏障，再写标记
        let persisted = store.commitWithdrawalVerified()
        if !persisted {
            withdrawalWriteGuard.markUnpersisted()
        }
        withdrawalCleanup()
        stage = .none
        initStarted = false
        cycle &+= 1
        deviceWait = nil
        networkRecovery?.stop()
        if withdrawalWriteGuard.isUnpersisted {
            scheduleWithdrawalWriteRetry(attempt: 1)
        }
    }

    // MARK: - 初始化（SDK 唯一入口）

    /// 登记一个初始化步骤（同名再登记则替换）。执行顺序只由 `PrivacyInitStep.order` 决定，与登记顺序无关；
    /// 不在固定顺序里的名字排在最后、按名字排序。`action` 抛错表示本次失败。
    /// TODO(rule-gaps): 步骤重复登记、缺失的处理规则未定义；这里替换、缺失的跳过。
    public func registerInitStep(name: String, action: @escaping () throws -> Void) {
        steps[name] = action
    }

    /// 异步设备注册步骤（APP-03b）：完成时主线程调 `done(成功与否)`，失败按退避重试；撤回后旧周期的结果作废。
    public func registerDeviceRegistration(_ action: @escaping (_ done: @escaping (Bool) -> Void) -> Void) {
        deviceRegistration = action
        steps[PrivacyInitStep.deviceRegister] = {}
    }

    /// 切换环境清掉设备凭据后重新注册（03 §3.6）：只在本同意周期已初始化时生效，旧退避链作废、从第 1 次开始。
    public func restartDeviceRegistration() {
        guard initStarted, effectiveDecision == .consented else { return }
        deviceChain &+= 1
        deviceWait = nil
        attemptDeviceRegister(attempt: 1, cycle: cycle)
    }

    /// 同意后的初始化，唯一入口（03 §3.5、§4.1）。只有当前生效的结论是「已同意当前版本」时才执行；
    /// 同一同意周期内只发起一次，重复调用不重复执行。
    /// 设备注册失败不阻塞其余步骤；设备注册按 1s、2s、4s…上限 60s 退避重试，成功即停（BR-ID-11）。
    /// 其余步骤抛错时本次忽略，不重试。TODO(rule-gaps): 其余 SDK 初始化失败后的处理规则未定义。
    public func onConsented(now _: Int64) {
        guard effectiveDecision == .consented, stage == .none, !initStarted else { return }
        initStarted = true
        let currentCycle = cycle
        for name in orderedStepNames() {
            if name == PrivacyInitStep.deviceRegister {
                attemptDeviceRegister(attempt: 1, cycle: currentCycle)
            } else {
                try? steps[name]?()
            }
        }
    }

    // MARK: - 内部

    var effectiveDecision: PrivacyDecision {
        // 撤回清理未完成，或撤回记录还没落盘：无论记录里写着什么，一律按基本模式（不初始化、不放行完整功能，R2-01、F-ALL-05）。
        if withdrawalWriteGuard.isUnpersisted || store.withdrawalCleanupPending || isBasicModeStored {
            return .basicMode
        }
        if store.decisionRaw == PrivacyDecision.consented.rawValue, consentIsCurrent {
            return .consented
        }
        return .notDecided
    }

    /// 基本模式：decision 与标记任一为基本模式即按基本模式（二者矛盾时取保守的一方：不初始化、不自动弹）。
    /// TODO(rule-gaps): decision 与 basicMode 互相矛盾时的恢复策略未定义。
    private var isBasicModeStored: Bool {
        store.decisionRaw == PrivacyDecision.basicMode.rawValue || store.basicMode
    }

    /// 已同意的版本不低于包内版本。版本按整数比较（"9" < "10"）；缺版本或不是整数按不作数处理（重新提示）。
    /// TODO(rule-gaps): 损坏记录、非法版本串的恢复策略未定义，这里保守地重新走首启闸门。
    private var consentIsCurrent: Bool {
        guard let stored = store.consentedVersion.flatMap(Self.policyVersion),
              let bundled = Self.policyVersion(bundledPolicyVersion)
        else {
            return false
        }
        guard stored >= bundled else { return false }
        guard let bundledAgreementVersion else { return true }
        guard let agreement = Self.policyVersion(bundledAgreementVersion),
              let accepted = store.consentedAgreementVersion.flatMap(Self.policyVersion) else { return false }
        return accepted >= agreement
    }

    static func policyVersion(_ text: String) -> Int? {
        guard !text.isEmpty, text.allSatisfy(\.isASCII), text.allSatisfy(\.isNumber) else {
            return nil
        }
        return Int(text)
    }

    private func initialStage() -> PrivacyPromptStage {
        switch effectiveDecision {
        case .consented, .basicMode:
            .none
        case .notDecided:
            .first
        }
    }

    /// 当场补同意只在服务端已经接受时记录，不重复排队首启上报。
    public func acceptedRenewal(now: Int64, displayed: ConsentVersions) -> Bool {
        guard effectiveDecision == .consented, stage == .none, allows(displayed) else { return false }
        store.commitConsent(version: displayed.privacy, agreement: displayed.agreement, atMillis: now, pending: false)
        return effectiveDecision == .consented && store.consentedVersion == displayed.privacy
            && store.consentedAgreementVersion == displayed.agreement
    }

    private func allows(_ displayed: ConsentVersions) -> Bool {
        displayed.covers(privacy: bundledPolicyVersion, agreement: bundledAgreementVersion)
            && displayed.covers(privacy: store.consentedVersion, agreement: store.consentedAgreementVersion)
    }

    /// BR-ID-11 细则。第二次拒绝仅暂停完整功能，保留旧记录和凭据；再次同意要重新启动设备注册。
    public func declinedRenewal() {
        guard effectiveDecision == .consented, stage == .none else { return }
        enterBasicMode()
        initStarted = false
        cycle &+= 1
        deviceWait = nil
        networkRecovery?.stop()
        onRenewalDeclined?()
    }

    private func enterBasicMode() {
        store.commitBasicMode()
    }

    /// 补写撤回记录；成功清内存标记。
    private func persistWithdrawal() -> Bool {
        raiseWithdrawalReadBarriers()
        guard store.commitWithdrawalVerified() else {
            return false
        }
        withdrawalWriteGuard.markPersisted()
        return true
    }

    private func scheduleWithdrawalWriteRetry(attempt: Int) {
        retryScheduler.schedule(delayMillis: Self.retryDelayMillis(afterFailure: attempt)) { [weak self] in
            guard let self, withdrawalWriteGuard.isUnpersisted else {
                return
            }
            if persistWithdrawal() {
                // 落盘后待清理标记在：再清一次，清干净才删标记。
                withdrawalCleanup()
            } else {
                scheduleWithdrawalWriteRetry(attempt: attempt + 1)
            }
        }
    }

    private func forceBasicModeIfCleanupPending() {
        guard store.withdrawalCleanupPending else { return }
        raiseWithdrawalReadBarriers()
        store.commitWithdrawal()
    }

    private func orderedStepNames() -> [String] {
        let known = PrivacyInitStep.order.filter { steps[$0] != nil }
        let extra = steps.keys.filter { !PrivacyInitStep.order.contains($0) }.sorted()
        return known + extra
    }

    /// 第 n 次失败后的等待：1s、2s、4s…，上限 60s。
    static func retryDelayMillis(afterFailure attempt: Int) -> Int64 {
        let exponent = min(max(attempt - 1, 0), 16)
        return min(retryBaseMillis << Int64(exponent), retryCapMillis)
    }

    func attemptDeviceRegister(attempt: Int, cycle attemptCycle: UInt64) {
        let chain = deviceChain
        guard attemptCycle == cycle, effectiveDecision == .consented else { return }
        runDeviceStep { [weak self] succeeded in
            guard let self, !succeeded, attemptCycle == cycle, chain == deviceChain else { return }
            waitForDeviceRetry(afterFailure: attempt, cycle: attemptCycle)
        }
    }

    /// 执行一次设备注册步骤，有结果时回调；同步步骤抛错算失败。没有登记步骤时不回调。
    func runDeviceStep(_ done: @escaping (Bool) -> Void) {
        if let deviceRegistration {
            deviceRegistration(done)
        } else if let action = steps[PrivacyInitStep.deviceRegister] {
            done((try? action()) != nil)
        }
    }
}
