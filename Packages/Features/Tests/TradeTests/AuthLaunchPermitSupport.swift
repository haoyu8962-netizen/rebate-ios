import CouliNetwork
import Foundation
@testable import Trade
import TradeJump
import XCTest

// FU-IOS-TB-AUTH-LAUNCH-PERMIT 的测试替身（D10-3930 / D10-3931）：可挂起的假 web_code 授权器、授权管理页与购买页的组合。

/// 可挂起的假授权器：默认每次 `authorize` 挂起，等测试 `finish`；`scripted` 里有结果时按序立即给。
/// 调用方任务被取消时记下这一次并以 `.cancelled` 结束（同真实授权器：只收自己那一次，之后的 `finish` 一律忽略）。
@MainActor
final class LaunchPermitWebCode: WebCodeAuthorizer {
    /// `available` 被读的次数：flow 每次 `pick` 读一次。控制器自己先 pick 一次、flow 里再 pick 一次，
    /// 读满两次即 flow 已走过选方式、（同一段没有等待）会话任务已排入。
    private(set) var availableReads = 0
    /// 第一次读 `available` 时同步调一次（授权管理页用它在会话任务之前排入自己的任务）。
    var onFirstAvailable: (@MainActor () -> Void)?
    /// 每次拉起带的 state（按拉起顺序；数量即拉起次数）。
    private(set) var states: [String] = []
    /// 被取消的是第几次拉起（按取消顺序）。
    private(set) var cancelled: [Int] = []
    var scripted: [AuthStepResult] = []
    private var waiting: [Int: CheckedContinuation<AuthStepResult, Never>] = [:]

    var available: Bool {
        availableReads += 1
        let hook = onFirstAvailable
        onFirstAvailable = nil
        hook?()
        return true
    }

    func authorize(authUrl _: String, state: String) async -> AuthStepResult {
        guard !Task.isCancelled else { return .cancelled }
        let index = states.count
        states.append(state)
        if !scripted.isEmpty {
            return scripted.removeFirst()
        }
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                waiting[index] = continuation
            }
        } onCancel: {
            Task { @MainActor [weak self] in
                self?.cancel(index)
            }
        }
    }

    /// 还挂着的拉起次数。
    var hanging: Int {
        waiting.count
    }

    /// 系统回调到达：第 `index` 次拉起还挂着就交结果并返回 true；已结束 / 已取消的忽略。
    @discardableResult
    func finish(_ index: Int, _ result: AuthStepResult) -> Bool {
        guard let continuation = waiting.removeValue(forKey: index) else { return false }
        continuation.resume(returning: result)
        return true
    }

    /// 用例收尾：把还挂着的都放掉。
    func release() {
        for index in waiting.keys.sorted() {
            finish(index, .cancelled)
        }
    }

    private func cancel(_ index: Int) {
        guard waiting[index] != nil else { return }
        cancelled.append(index)
        finish(index, .cancelled)
    }
}

enum LaunchPermitFixtures {
    /// 授权上下文（auth-url 响应、30101 的 data）。
    static func authData(_ state: String) -> TradeObject {
        ["auth_url": "https://oauth.test/a?state=" + state, "state": state, "auth_methods": ["web_code"]]
    }

    static let credential = AuthStepResult.credential(.webCode("code-1"))

    /// 30104：按新下发的方式重来（同一种 web_code 仍可用）。
    static func recoverable() -> ApiResult {
        TradeFixtures.fail(30104, ["reason": "method_not_allowed"])
    }

    static func bound() -> ApiResult {
        TradeFixtures.ok(["platform": "taobao", "status": "active"])
    }
}

/// 固定时长的收敛等待（约 0.2 秒）：不看任何条件，新旧行为都走完；红断言放在它之后。
@MainActor
func launchPermitDrain() async {
    for _ in 0..<40 {
        try? await Task.sleep(nanoseconds: 5_000_000)
    }
}

/// 授权管理页 + 假网络（auth-url / bindings 由测试逐次回答）+ 可挂起授权器。
@MainActor
final class LaunchPermitManageRig {
    let api = FakeTradeApi()
    let ports = FakePorts()
    let owned = Locked(true)
    let web: LaunchPermitWebCode
    let controller: AuthManageController

    init(web shared: LaunchPermitWebCode? = nil) {
        let web = shared ?? LaunchPermitWebCode()
        self.web = web
        let owned = owned
        controller = AuthManageController(
            api: api, executor: TradeJumpExecutor(ports: ports, baichuan: UnavailableBaichuan(), sink: FakeSink()),
            ports: ports, webCode: web, baichuan: UnavailableBaichuan(), stillOwned: { owned.get() }
        )
        api.auto = { call in
            call.operationId == TradeOperations.listUnionBindings
                ? TradeFixtures.ok(["items": [["platform": "taobao", "status": "unbound"]]]) : nil
        }
    }

    var authUrls: Int {
        api.calls(TradeOperations.getUnionAuthUrl).count
    }

    var binds: [ApiCall] {
        api.calls(TradeOperations.bindUnion)
    }

    /// 加载完列表、点【去授权】、auth-url 已发出并在途。
    func tapUntilAuthUrlInFlight() async {
        controller.load()
        await eventually("前提：列表已加载") { controller.state.phase == .content }
        controller.authorize("taobao")
        await eventually("前提：auth-url 已发出") { authUrls == 1 }
    }

    /// 走到第一次授权会话已拉起、正挂着。
    func tapUntilSessionHanging() async {
        await tapUntilAuthUrlInFlight()
        replyAuthUrl(0, state: "st1")
        await eventually("前提：授权会话已拉起") { web.hanging > 0 }
    }

    /// 走到 bindings 已发出并在途（第一次拉起立即给凭证）。
    func tapUntilBindInFlight() async {
        web.scripted = [LaunchPermitFixtures.credential]
        await tapUntilAuthUrlInFlight()
        replyAuthUrl(0, state: "st1")
        await eventually("前提：bindings 已发出") { binds.count == 1 }
    }

    func replyAuthUrl(_ nth: Int, state: String) {
        reply(TradeOperations.getUnionAuthUrl, nth, TradeFixtures.ok(LaunchPermitFixtures.authData(state)))
    }

    func replyBind(_ nth: Int, _ result: ApiResult) {
        reply(TradeOperations.bindUnion, nth, result)
    }

    private func reply(_ operation: String, _ nth: Int, _ result: ApiResult) {
        guard let index = api.index(of: operation, nth: nth) else {
            XCTFail("没有第 \(nth) 个 \(operation)")
            return
        }
        api.reply(index, result)
    }
}

/// 购买页 + 假网络 + 可挂起授权器（PurchaseHarness 的授权器不能挂起，另组一份）。
@MainActor
final class LaunchPermitPurchaseRig {
    let api = FakeTradeApi()
    let ports = FakePorts()
    let env = FakeEnv(card: TradeFixtures.card())
    let pending = MemoryPurchasePending()
    let sleeper = ManualSleeper()
    let web: LaunchPermitWebCode
    let controller: OpenPurchaseController

    init(web shared: LaunchPermitWebCode? = nil) {
        let web = shared ?? LaunchPermitWebCode()
        self.web = web
        let sleeper = sleeper
        controller = OpenPurchaseController(
            api: api, executor: TradeJumpExecutor(ports: ports, baichuan: UnavailableBaichuan(), sink: FakeSink()),
            ports: ports, env: env, pending: pending, counter: AuthSheetCounter(),
            tips: JumpTipService(api: api) { "user-1" }, webCode: web, baichuan: UnavailableBaichuan(),
            sleep: { await sleeper.sleep($0) }
        )
        api.auto = { call in
            call.operationId == TradeOperations.getTips
                ? TradeFixtures.ok(["jump_tip": ["taobao": "2026-10-01T00:00:00+08:00"]]) : nil
        }
    }

    var opens: [ApiCall] {
        api.calls(TradeOperations.openLink)
    }

    var binds: [ApiCall] {
        api.calls(TradeOperations.bindUnion)
    }

    /// 本页登记的待办的类别（没有为 nil）。
    var pendingKind: String? {
        TJSON.string(pending.peek()?["kind"])
    }

    static let idleSheet = PurchaseDialog.authSheet(platform: "taobao", busy: false)
    static let declined = PurchaseDialog.authDeclined(platform: "taobao", failed: false)
    static let failed = PurchaseDialog.authDeclined(platform: "taobao", failed: true)

    /// 点购买 → 30101 → AuthSheet 可点。
    func openAuthSheet() async {
        controller.buy(env.card, spm: nil)
        await eventually("前提：open 已发出") { opens.count == 1 }
        reply(TradeOperations.openLink, 0, TradeFixtures.fail(30101, LaunchPermitFixtures.authData("st1")))
        await eventually("前提：AuthSheet 已弹出") { controller.state.dialog == Self.idleSheet }
    }

    /// 走到授权会话已拉起、正挂着。
    func tapUntilSessionHanging() async {
        await openAuthSheet()
        controller.authorize()
        await eventually("前提：授权会话已拉起") { web.hanging > 0 }
    }

    /// 走到 bindings 已发出并在途（第一次拉起立即给凭证）。
    func tapUntilBindInFlight() async {
        web.scripted = [LaunchPermitFixtures.credential]
        await openAuthSheet()
        controller.authorize()
        await eventually("前提：bindings 已发出") { binds.count == 1 }
    }

    func reply(_ operation: String, _ nth: Int, _ result: ApiResult) {
        guard let index = api.index(of: operation, nth: nth) else {
            XCTFail("没有第 \(nth) 个 \(operation)")
            return
        }
        api.reply(index, result)
    }

    /// 二选一里点【仍去购买（无返利）】发出的 open 带的原因（没发出为 nil）。
    func noRebateReasonAfterBuying() async -> String? {
        let before = opens.count
        controller.buyWithoutRebate(controller.state.dialogTicket)
        await launchPermitDrain()
        guard opens.count == before + 1, let call = opens.last else { return nil }
        return TradeFixtures.body(call)["no_rebate_reason"] as? String
    }
}
