import CouliNetwork
import Foundation

/// 劳务协议页状态。
public struct LaborSnapshot: Equatable, Sendable {
    public enum Phase: Equatable, Sendable {
        case loading, content, error, unavailable
    }

    public var phase: Phase
    public var version: String?
    public var text: String?
    public var sha256: String?
    public var checked = false
    public var signing = false
    public var awaitingIdentity = false
    public var showsSigning: Bool {
        signing && !awaitingIdentity
    }

    public var showsRecheck: Bool {
        awaitingIdentity
    }

    public var error: Notice?
    /// 协议已更新的提示（labor_agreement.resign_hint）：签过旧版、因新版要重签而进来，或签署时后台已发新版、本页换成新版正文。显示在顶部，
    /// 代替首次签署的说明句。
    public var updateNotice: Notice?
    /// 这份协议内容所属的身份（共性第 52 条）：读取时绑定，【同意并签署】回调带上它。
    public var owner: WalletOwner
}

/// 劳务协议签署执行器（LaborAgreement 路由，只有 in_app；BR-WDR-31，FUND-05，G02）：全文可滚动、可被读屏完整读到；勾选默认不勾，勾选后
/// 【同意并签署】可用；签署成功后出栈回 Withdraw（不重放、由用户再点【提交】）。接口契约没有（G02）：只由 Debug 假服务实现（`LaborBackend`）；
/// Release 全文区显示「协议正文暂未提供」，【同意并签署】置灰，不发请求。sha256 取服务端返回的值原样回传。只在主线程使用。
@MainActor
public final class LaborAgreementController: ObservableObject, IdentityResumable {
    @Published public private(set) var state: LaborSnapshot
    let tasks = SettlingTasks()
    let deps: WalletDeps
    public var page: UUID?
    public let visibility = PageVisibility()
    private var left = false
    private var serial = 0
    private var loadSeq = 0
    private var deferredBack = false
    private var completed = false
    /// 签署时服务端答复「这份协议不是当前版本」：此后读到的正文都带「协议已更新」提示，会话换代时清掉。
    private var replaced = false
    /// 因身份暂时未知中止的读取与签署结果（FU-IOS-0712 整体重理：与各资金页同一套机制；签署不重放，只在身份确认后采用已到的结果）。
    public let deferral = IdentityDeferral()

    public init(deps: WalletDeps) {
        self.deps = deps
        // 本页的固定身份在构造时一次性取得（共性第 65 条）
        state = LaborSnapshot(phase: deps.labor == nil ? .unavailable : .loading, owner: deps.env.currentOwner())
    }

    public var gate: RetryAfterGate {
        deps.gates.labor
    }

    public var signEnabled: Bool {
        state.phase == .content && state.checked && !state.signing && !state.awaitingIdentity && !completed && !deps
            .gates.labor.active
    }

    public func load() {
        guard let backend = deps.labor, !left, !state.signing, !state.awaitingIdentity, !completed else { return }
        let owner = state.owner
        // 当前会话已不是本页身份：不读，内容不绑到别的账号；身份暂时未知：记待补取并结算为可重试的失败态
        guard admitLoad(deps.env.check(owner)) else { return }
        if deps.gates.read.active {
            serial += 1
            state.phase = .error
            state.error = Notice("error.42901", id: serial)
            return
        }
        // 读取请求序号（共性第 19 条同类）：重试、会话换代各发一次时，只收最新一次
        loadSeq += 1
        let request = loadSeq
        state.phase = .loading
        state.error = nil
        let tasks = tasks
        tasks.begin()
        Task { @MainActor [weak self] in
            defer { tasks.end() }
            let result = await backend.current(owner: owner.request)
            guard let self, !left, loadSeq == request, state.owner == owner, admitLoad(deps.env.check(owner)) else {
                return
            }
            loaded(result)
        }
    }

    /// 页面【重试】：照常读取；身份暂时未知时请 App 立即核对一次。
    public func retry() {
        load()
        if deferral.isPending {
            deps.env.recheckIdentity()
        }
    }

    /// 本页重试只核对身份，不重发签署。
    public func recheckIdentity() {
        guard !left, state.awaitingIdentity else { return }
        deps.env.recheckIdentity()
    }

    public func whenIdle() async {
        await tasks.whenIdle()
    }

    public func resumeAfterIdentityConfirmed() {
        guard !left else { return }
        deferral.resume()
    }

    /// 读取的身份核对：暂时未知 → 记待补取，没有内容时结算为可重试的失败态（不是无出口的加载）；已换代 → 丢弃。
    private func admitLoad(_ check: IdentityCheck) -> Bool {
        deferral.admit(check, slot: "current", resume: { [weak self] in self?.load() }, settle: {
            if state.phase != .content {
                state.phase = .error
                state.error = nil
            }
        })
    }

    private func loaded(_ result: ApiResult) {
        let data: [String: Any]? = if case let .success(raw, _, _) = result {
            WalletJSON.parse(raw) as? [String: Any]
        } else {
            nil
        }
        if let version = data?["version"] as? String, let text = data?["text"] as? String,
           let sha = data?["text_sha256"] as? String {
            state = LaborSnapshot(phase: .content, version: version, text: text, sha256: sha, owner: state.owner)
            // 不用再签（别的设备已签，或上次结果未知其实已签成）：每个版本只签一次（BR-WDR-31），回 Withdraw 由 rules 重查
            if data?["need_sign"] as? Bool == false {
                completed = true
                back()
                return
            }
            if replaced || data?["signed_version"] is String {
                serial += 1
                state.updateNotice = Notice("labor_agreement.resign_hint", id: serial)
            }
            return
        }
        // 读取错误统一处理（共性第 3 条）：42901 更新共享截止时间、5xxxx 带 trace6
        let error = WalletErrors.of(result)
        if error.kind == .retryAfter {
            deps.gates.read.start(error.disableMillis)
        }
        serial += 1
        state = LaborSnapshot(phase: .error, error: error.notice(id: serial), owner: state.owner)
    }

    /// 页面的勾选：只作用于屏幕上那一版（BR-WDR-31：不得沿用旧版本的勾选）。
    public func toggle(on shown: LaborSnapshot) {
        guard shows(shown) else { return }
        toggle(owner: shown.owner)
    }

    /// 页面的【同意并签署】：只签屏幕上那一版。
    public func sign(_ shown: LaborSnapshot) {
        guard shows(shown) else { return }
        sign(owner: shown.owner)
    }

    /// 渲染时的协议是否仍是当前这份（版本与摘要都相同）。
    private func shows(_ shown: LaborSnapshot) -> Bool {
        shown.version == state.version && shown.sha256 == state.sha256
    }

    /// 勾选回调带渲染这份协议时的身份（共性第 59 条）：换代后到达的旧勾选不作用于新会话读到的协议。
    public func toggle(owner: WalletOwner) {
        guard !left, owner == state.owner, deps.env.isCurrent(owner), state.phase == .content, !state.signing else {
            return
        }
        state.checked.toggle()
    }

    /// 【同意并签署】：`owner` 是渲染这份协议时的身份（共性第 52 条）。
    public func sign(owner: WalletOwner) {
        guard let backend = deps.labor, signEnabled, !left, owner == state.owner, deps.env.isCurrent(owner),
              let version = state.version, let sha = state.sha256
        else { return }
        state.signing = true
        state.error = nil
        let tasks = tasks
        tasks.begin()
        Task { @MainActor [weak self] in
            defer { tasks.end() }
            let result = await backend.sign(version: version, textSha256: sha, owner: owner.request)
            self?.signArrived(result, owner: owner)
        }
    }

    /// 签署结果的身份核对：暂时未知 → 不采用、记下（身份确认后仍是本页身份才采用，不重放签署）；已换代 → 丢弃。
    private func signArrived(_ result: ApiResult, owner: WalletOwner) {
        guard !left, state.owner == owner else { return }
        guard deferral.admit(deps.env.check(owner), slot: "sign", resume: { [weak self] in
            self?.signArrived(result, owner: owner)
        }, settle: { state.awaitingIdentity = true }) else { return }
        state.awaitingIdentity = false
        signed(result)
    }

    private func signed(_ result: ApiResult) {
        state.signing = false
        if case .success = result {
            completed = true
            // 出栈回 Withdraw 是导航：页面此刻不可见时留到回到可见再做（共性第 37、41 条）
            back()
            return
        }
        if Self.agreementReplaced(result) {
            reloadReplaced()
            return
        }
        let error = WalletErrors.of(result)
        if error.kind == .retryAfter {
            deps.gates.labor.start(error.disableMillis)
        }
        serial += 1
        state.error = error.notice(id: serial)
    }

    /// 用户看到的不是当前有效协议：版本已换（10004 labor_agreement），或正文摘要对不上（20001 fields 含 text_sha256）。
    private static func agreementReplaced(_ result: ApiResult) -> Bool {
        let input = WalletErrors.outcomeInput(result)
        return (input.code == 10004 && input.data["consent_type"] == "labor_agreement")
            || (input.code == 20001 && input.fields.contains("text_sha256"))
    }

    /// 旧正文、版本、摘要与勾选一起清掉，再重新读取并核对；不代用户勾选，也不重发签署（BR-WDR-31：每个版本由用户读过后自己签）。
    private func reloadReplaced() {
        replaced = true
        state = LaborSnapshot(phase: .loading, owner: state.owner)
        load()
    }

    private func back() {
        guard visibility.now, let page else {
            deferredBack = true
            return
        }
        _ = deps.env.close(page: page)
    }

    public func setVisible(_ shown: Bool) {
        visibility.set(shown)
        guard shown, !left, deferredBack else { return }
        deferredBack = false
        back()
    }

    public func sessionChanged(_ owner: WalletOwner) {
        guard !left else { return }
        deferredBack = false
        completed = false
        replaced = false
        loadSeq += 1
        deferral.reset()
        state = LaborSnapshot(phase: deps.labor == nil ? .unavailable : .loading, owner: owner)
        load()
    }

    public func leave() {
        left = true
        loadSeq += 1
        deferral.reset()
    }
}
