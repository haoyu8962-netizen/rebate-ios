import CouliNetwork
import Foundation
@testable import Trade
import TradeJump
import XCTest

/// BR-ID-17、BR-ID-18，app-auth-manage.md §2。补 AuthManageDelayedFailureTests 没测到的三种：首次取授权地址在后台失败、
/// 原页关闭后由新页等待确认、本页被 Help 盖过又回来仍在确认。切后台不算离开，回到栈顶的本页要按真实原因提示一次。
/// 后台里取到地址但被拦、用户取消仍不提示（D10-3931 ②），见 AuthLaunchPermitManageTests 与 AuthManageDelayedFailureTests。
@MainActor
final class AuthManageVisibilityNoticeTests: XCTestCase {
    private struct Failure {
        let why: String
        let result: ApiResult
        let key: String
    }

    /// 切后台之前，页面停在哪一步。
    private enum Scenario: CaseIterable {
        case requestingAddress
        /// 取地址途中被 Help 盖过，回来仍在取。
        case addressAfterHelp
        case reopenedPage
        case returnedFromHelp
    }

    private enum Exit: CaseIterable {
        case pop
        case help
        case switchAccount
    }

    private static let transport = Failure(
        why: "没有拿到结果",
        result: .transportFailure(kind: "timeout", httpStatus: nil, idempotencyKey: nil, pendingKeyUnknown: false),
        key: AuthManageController.networkKey
    )
    private static let addressFailures = [
        Failure(
            why: "站长授权不可用", result: TradeFixtures.fail(30101, ["reason": "auth_unavailable"]),
            key: "error.30101.auth_unavailable"
        ),
        Failure(why: "限流", result: TradeFixtures.fail(42901, disableMillis: 60000), key: "error.42901"),
        transport,
    ]
    private static let bindingFailures = [
        Failure(why: "绑定冲突", result: TradeFixtures.fail(30151), key: "error.30151"),
        Failure(
            why: "凭证无效", result: TradeFixtures.fail(30104, ["reason": "credential_invalid"]),
            key: AuthManageController.authFailedKey
        ),
        transport,
    ]

    // MARK: - 回来提示一次

    func testFirstAddressFailureInBackgroundShowsOnceOnReturn() async {
        await checkShownOnce(.requestingAddress, Self.addressFailures)
    }

    func testAddressFailureInBackgroundShowsAfterReturningFromHelp() async {
        await checkShownOnce(.addressAfterHelp, Self.addressFailures)
    }

    func testReopenedPageShowsBackgroundBindingFailureOnceOnReturn() async {
        await checkShownOnce(.reopenedPage, Self.bindingFailures)
    }

    func testPageReturnedFromHelpShowsBackgroundBindingFailureOnceOnReturn() async {
        await checkShownOnce(.returnedFromHelp, Self.bindingFailures)
    }

    /// 提交凭证的下层页也收到同一结果。只有栈顶的新页提示，关掉新页后旧页不补。
    func testOnlyTopPageShowsBackgroundFailureWhenOriginIsStillBelow() async {
        for failure in Self.bindingFailures {
            let stack = ManageStack()
            guard let lower = await stack.openAndSubmit() else { return }
            let upper = await stack.open()
            XCTAssertEqual(upper.state.confirmingPlatform, "taobao", "前提：新页也在等待确认")
            stack.setActive(false)
            stack.reply(TradeOperations.bindUnion, failure.result)
            await launchPermitDrain()
            await assertShownOnceOnReturn(stack, upper, failure)
            XCTAssertNil(lower.state.toast, "\(failure.why)：下层页不提示")
            stack.pop()
            await launchPermitDrain()
            XCTAssertTrue(lower.canPresentResult, "前提：旧页已回到栈顶")
            XCTAssertNil(lower.state.toast, "\(failure.why)：旧页不补提示")
            stack.assertNoReplay(binds: 1, failure.why)
        }
    }

    // MARK: - 不补提示

    /// 在后台里出栈、被 Help 覆盖或换号，不论先后，失败都不再提示。
    func testExitBeforeOrAfterBackgroundFailureDropsNotice() async {
        for scenario in Scenario.allCases {
            for exit in Exit.allCases {
                for exitsFirst in [true, false] {
                    await checkDropped(scenario, exit, exitsFirst: exitsFirst)
                }
            }
        }
    }

    /// 回到本页后又被 Help 盖住，这时才失败。之前回来过不能留下提示资格。
    func testFailureUnderHelpStaysSilentAfterReturn() async {
        for scenario in [Scenario.reopenedPage, .returnedFromHelp] {
            let stack = ManageStack()
            guard let page = await reach(scenario, stack) else { return }
            stack.setHelp(true)
            stack.reply(TradeOperations.bindUnion, TradeFixtures.fail(30151))
            await launchPermitDrain()
            XCTAssertNil(page.state.busyPlatform, "前提：盖住期间已收到失败，\(scenario)")
            stack.setHelp(false)
            await launchPermitDrain()
            XCTAssertTrue(page.canPresentResult)
            XCTAssertNil(page.state.toast, "\(scenario)")
            stack.assertNoReplay(binds: 1, "\(scenario)")
        }
    }

    /// 对照：新页在后台里等到成功，回来只刷新列表。
    func testReopenedPageRefreshesSilentlyAfterBackgroundSuccess() async {
        let stack = ManageStack()
        guard let page = await reach(.reopenedPage, stack) else { return }
        stack.setActive(false)
        stack.listStatus.set("active")
        stack.reply(TradeOperations.bindUnion, LaunchPermitFixtures.bound())
        await launchPermitDrain()
        stack.setActive(true)
        await eventually("回来后按列表显示已授权") { page.state.rows.first?.authorized == true }
        XCTAssertNil(page.state.toast)
        XCTAssertNil(page.state.busyPlatform)
        stack.assertNoReplay(binds: 1, "成功")
    }
}

// MARK: - 步骤与核对

private extension AuthManageVisibilityNoticeTests {
    /// 走到切后台之前，返回此刻在栈顶的授权管理页。前提不成立时已记失败，返回 nil。
    private func reach(_ scenario: Scenario, _ stack: ManageStack) async -> AuthManageController? {
        let page: AuthManageController
        switch scenario {
        case .requestingAddress, .addressAfterHelp:
            page = await stack.open()
            page.authorize("taobao")
            await eventually("前提：首次取授权地址在途") { stack.authUrls == 1 }
            guard stack.authUrls == 1 else { return nil }
            if scenario == .addressAfterHelp {
                stack.setHelp(true)
                XCTAssertFalse(page.canPresentResult, "前提：Help 盖住本页")
                stack.setHelp(false)
            }
            XCTAssertEqual(page.state.stage, .requestingAddress)
        case .reopenedPage:
            guard await stack.openAndSubmit() != nil else { return nil }
            stack.pop()
            page = await stack.open()
            XCTAssertEqual(page.state.confirmingPlatform, "taobao", "前提：新页显示确认中")
        case .returnedFromHelp:
            guard let origin = await stack.openAndSubmit() else { return nil }
            page = origin
            stack.setHelp(true)
            XCTAssertFalse(page.canPresentResult, "前提：Help 盖住本页")
            stack.setHelp(false)
            XCTAssertEqual(page.state.confirmingPlatform, "taobao", "前提：回来仍在确认")
        }
        XCTAssertTrue(page.canPresentResult, "前提：本页在前台栈顶")
        XCTAssertNil(page.state.toast)
        return page
    }

    private func operation(_ scenario: Scenario) -> String {
        submits(scenario) ? TradeOperations.bindUnion : TradeOperations.getUnionAuthUrl
    }

    private func submits(_ scenario: Scenario) -> Bool {
        scenario != .requestingAddress && scenario != .addressAfterHelp
    }

    private func checkShownOnce(_ scenario: Scenario, _ failures: [Failure]) async {
        let binds = submits(scenario) ? 1 : 0
        for failure in failures {
            let stack = ManageStack()
            guard let page = await reach(scenario, stack) else { return }
            stack.setActive(false)
            stack.reply(operation(scenario), failure.result)
            await launchPermitDrain()
            XCTAssertNil(page.state.busyPlatform, "\(failure.why)：等待已结束")
            await assertShownOnceOnReturn(stack, page, failure)
            XCTAssertEqual(page.state.rows.first?.canAuthorize, true, "\(failure.why)：仍未授权，可再点")
            stack.assertNoReplay(binds: binds, failure.why)
            // 停掉限流计时。
            stack.pop()
        }
    }

    private func assertShownOnceOnReturn(
        _ stack: ManageStack, _ page: AuthManageController, _ failure: Failure
    ) async {
        XCTAssertNil(page.state.toast, "\(failure.why)：后台里不发提示")
        stack.setActive(true)
        await launchPermitDrain()
        XCTAssertEqual(page.state.toast?.key, failure.key, "\(failure.why)：回来按真实原因提示")
        page.consumeToast()
        stack.setActive(false)
        stack.setActive(true)
        await launchPermitDrain()
        XCTAssertNil(page.state.toast, "\(failure.why)：同一结果只提示一次")
    }

    private func checkDropped(_ scenario: Scenario, _ exit: Exit, exitsFirst: Bool) async {
        let why = "\(scenario)，\(exit)，\(exitsFirst ? "先离开后失败" : "先失败后离开")"
        let failure = submits(scenario) ? Self.bindingFailures[0] : Self.addressFailures[0]
        let stack = ManageStack()
        guard let page = await reach(scenario, stack) else { return }
        stack.setActive(false)
        if exitsFirst {
            leave(stack, exit)
        }
        stack.reply(operation(scenario), failure.result)
        await launchPermitDrain()
        if !exitsFirst {
            leave(stack, exit)
        }
        stack.setActive(true)
        await launchPermitDrain()
        XCTAssertNil(page.state.toast, why)
        if exit == .help {
            stack.setHelp(false)
            await launchPermitDrain()
            XCTAssertTrue(page.canPresentResult, "\(why)：前提是本页已回到栈顶")
            XCTAssertNil(page.state.toast, "\(why)：关掉 Help 后也不补")
        } else {
            let next = await stack.open()
            await launchPermitDrain()
            XCTAssertNil(next.state.toast, "\(why)：之后打开的页面不接旧提示")
            XCTAssertNil(page.state.toast, why)
        }
        XCTAssertEqual(page.revoked, exit == .switchAccount, why)
        stack.assertNoReplay(binds: submits(scenario) ? 1 : 0, why)
    }

    private func leave(_ stack: ManageStack, _ exit: Exit) {
        switch exit {
        case .pop: stack.pop()
        case .help: stack.setHelp(true)
        case .switchAccount: stack.switchAccount()
        }
    }
}

/// 几个授权管理页共用一份确认记录、假网络与授权器。前后台与覆盖的通知次序照 AppTrade.refreshVisibility：
/// 不在栈顶的先 `covered`，可见性变了才通知前后台。Help 用 `helpOnTop` 表示。
@MainActor
private final class ManageStack {
    @MainActor
    private final class Page {
        let controller: AuthManageController
        let shown: Locked<Bool>

        init(_ controller: AuthManageController, shown: Locked<Bool>) {
            self.controller = controller
            self.shown = shown
        }
    }

    let listStatus = Locked("unbound")
    private let api = FakeTradeApi()
    private let ports = FakePorts()
    private let web = LaunchPermitWebCode()
    private let confirmations = AuthManageConfirmations()
    private let account = Locked(RequestOwnership(account: "user-a", generation: 1, epoch: 0))
    private var pages: [Page] = []
    private var active = true
    private var helpOnTop = false

    init() {
        let status = listStatus
        api.auto = { call in
            call.operationId == TradeOperations.listUnionBindings
                ? TradeFixtures.ok(["items": [["platform": "taobao", "status": status.get()]]]) : nil
        }
    }

    var authUrls: Int {
        api.calls(TradeOperations.getUnionAuthUrl).count
    }

    /// 在栈顶打开一个授权管理页，等列表加载完。
    func open() async -> AuthManageController {
        let shown = Locked(true)
        let account = account
        let owner = account.get()
        let controller = AuthManageController(
            api: api, executor: TradeJumpExecutor(ports: ports, baichuan: UnavailableBaichuan(), sink: FakeSink()),
            ports: ports, webCode: web, baichuan: UnavailableBaichuan(), ownership: owner,
            confirmations: confirmations, resultVisible: { _ in shown.get() }, stillOwned: { account.get() == owner }
        )
        pages.append(Page(controller, shown: shown))
        refresh()
        controller.load()
        await eventually("前提：列表已加载") { controller.state.phase == .content }
        return controller
    }

    /// 打开一页并提交凭证，绑定请求在途。
    func openAndSubmit() async -> AuthManageController? {
        web.scripted = [LaunchPermitFixtures.credential]
        let controller = await open()
        controller.authorize("taobao")
        await eventually("前提：auth-url 已发出") { authUrls == 1 }
        guard authUrls == 1 else { return nil }
        reply(TradeOperations.getUnionAuthUrl, TradeFixtures.ok(LaunchPermitFixtures.authData("st1")))
        await eventually("前提：凭证已提交") { api.calls(TradeOperations.bindUnion).count == 1 }
        return api.calls(TradeOperations.bindUnion).count == 1 ? controller : nil
    }

    func pop() {
        pages.popLast()?.controller.leave()
        refresh()
    }

    func setHelp(_ onTop: Bool) {
        helpOnTop = onTop
        refresh()
    }

    func setActive(_ value: Bool) {
        active = value
        refresh()
    }

    func switchAccount() {
        account.set(RequestOwnership(account: "user-b", generation: 2, epoch: 0))
        for page in pages {
            page.controller.sessionChanged()
        }
    }

    /// 回答这一类的第一个请求。每例只应发出一个。
    func reply(_ operation: String, _ result: ApiResult) {
        guard let index = api.index(of: operation) else {
            XCTFail("没有发出 \(operation)")
            return
        }
        api.reply(index, result)
    }

    /// 只取过一次授权地址，没有再次提交或拉起。
    func assertNoReplay(binds: Int, _ why: String, line: UInt = #line) {
        XCTAssertEqual(authUrls, 1, "\(why)：不重取授权地址", line: line)
        XCTAssertEqual(api.calls(TradeOperations.bindUnion).count, binds, "\(why)：不重复提交", line: line)
        XCTAssertEqual(web.states.count, binds, "\(why)：不重复拉起授权", line: line)
    }

    private func refresh() {
        let top = helpOnTop ? nil : pages.last
        for page in pages {
            if page !== top {
                page.controller.covered()
            }
            let visible = active && page === top
            guard visible != page.shown.get() else { continue }
            page.shown.set(visible)
            if visible {
                page.controller.onForeground()
            } else {
                page.controller.onBackground()
            }
        }
    }
}
