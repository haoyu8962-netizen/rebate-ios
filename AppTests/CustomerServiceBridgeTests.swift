import BridgeHost
@testable import Couli
import Foundation
import MeCore
import Router
import XCTest

/// 自有 H5 页点【联系客服】→ 桥 cs.open → 统一客服出口（契约 bridge.schema.json `cs.open`，BR-ID-33 细则、BR-ID-04 细则「未安装微信时」）。
@MainActor
final class CustomerServiceBridgeTests: CustomerServiceBridgeTestCase {
    // MARK: - 打开

    /// 登录与游客都能用；打开的是配置原串，页面给的 entry、context 与账号都不进链接；回包只有 opened。
    func testTapOpensConfiguredLinkForMemberAndGuest() async throws {
        for account in ["user-a", nil] {
            let rig = try await rig(account: account)
            let label = account ?? "游客"
            let declared = try await rig.declaresCustomerService()
            XCTAssertEqual(declared, true, "\(label)：H5 has('cs.open')")
            try await rig.tap()
            await rig.waitAttempt()
            XCTAssertEqual(rig.ports.attempts, [MeSamples.kf], label)
            rig.ports.finish(0, opened: true)
            let reply = try await rig.waitReplies(1)[0]
            XCTAssertEqual(reply.id, "cs-1")
            XCTAssertEqual(reply.code, BridgeCode.ok, label)
            XCTAssertEqual(reply.data?.count, 1, label)
            XCTAssertEqual(reply.opened, true, label)
            XCTAssertTrue(rig.shown.isEmpty, "\(label)：成功不出半屏")
            rig.close()
        }
    }

    /// 「我的」的真实入口（AppMe.cs → 系统端口）接到桥上。
    func testProductionEntryIsUsed() async throws {
        let rig = try await rig(productionEntry: true)
        try await rig.tap()
        let reply = try await rig.waitReplies(1)[0]
        XCTAssertEqual(reply.opened, true)
        XCTAssertEqual(rig.app.system.opened, [MeSamples.kf])
        XCTAssertNil(rig.app.me.cs.sheet)
    }

    // MARK: - 打不开：opened=false 且原生已给提示

    func testOpenFailureShowsNativeSheet() async throws {
        let rig = try await rig()
        try await rig.tap()
        await rig.waitAttempt()
        XCTAssertTrue(rig.shown.isEmpty, "结果出来前不出半屏")
        rig.ports.finish(0, opened: false)
        try await assertNotOpened(rig, sheet: CsEntryDecision.openFailed, copyText: MeSamples.kf)
        XCTAssertEqual(rig.ports.attempts.count, 1, "不自动重试")
    }

    func testMissingWechatShowsHintWithoutOpening() async throws {
        let rig = try await rig()
        rig.app.system.wechat = "no"
        try await rig.tap()
        try await assertNotOpened(rig, sheet: CsEntryDecision.wechatMissing, copyText: MeSamples.kf)
        XCTAssertEqual(rig.ports.attempts, [])
    }

    func testMissingConfigurationOffersHelpOnly() async throws {
        let rig = try await rig(kf: nil)
        try await rig.tap()
        try await assertNotOpened(rig, sheet: CsEntryDecision.helpOnly, copyText: nil)
        XCTAssertEqual(rig.ports.attempts, [], "页面给的地址不能顶替配置")
    }

    private func assertNotOpened(
        _ rig: CsBridgeRig, sheet: String, copyText: String?, file: StaticString = #filePath, line: UInt = #line
    ) async throws {
        let reply = try await rig.waitReplies(1, file: file, line: line)[0]
        XCTAssertEqual(reply.code, BridgeCode.ok, file: file, line: line)
        XCTAssertEqual(reply.data?.count, 1, file: file, line: line)
        XCTAssertEqual(reply.opened, false, file: file, line: line)
        XCTAssertEqual(rig.shown.map(\.decision.sheetRaw), [sheet], file: file, line: line)
        XCTAssertEqual(rig.entry.sheet?.decision.copyText, copyText, file: file, line: line)
        XCTAssertEqual(rig.entry.sheet?.fromRoute, "Help", "发起页取路由名，不取页面自报的 entry", file: file, line: line)
    }

    // MARK: - 重入

    func testDoubleTapOpensOnceAndLaterTapWorks() async throws {
        let rig = try await rig()
        try await rig.tap()
        await rig.waitAttempt()
        try await rig.tap()
        let refused = try await rig.waitReplies(1)[0]
        XCTAssertEqual(refused.id, "cs-2", "第一次仍在等真实结果")
        XCTAssertNotEqual(refused.code, BridgeCode.ok)
        XCTAssertEqual(rig.ports.attempts.count, 1)
        rig.ports.finish(0, opened: true)
        let first = try await rig.waitReplies(2)[1]
        XCTAssertEqual(first.id, "cs-1")
        XCTAssertEqual(first.opened, true)

        try await rig.tap()
        await waitUntil("结束后不能再点") { rig.ports.attempts.count == 2 }
        rig.ports.finish(1, opened: true)
        let third = try await rig.waitReplies(3)[2]
        XCTAssertEqual(third.opened, true)
        XCTAssertTrue(rig.shown.isEmpty)
    }

    // MARK: - 切页失效

    /// 等结果时去了别的页：迟到的失败不弹在新页上；立刻返回也不补弹。
    func testLeavingPageDropsLateFailure() async throws {
        for returns in [false, true] {
            let rig = try await rig()
            try await rig.tap()
            await rig.waitAttempt()
            rig.app.router.open(RouteRequest(route: "Settings", from: .inApp))
            XCTAssertEqual(rig.app.router.path.map(\.route), ["Help", "Settings"], "夹具前提")
            if returns {
                rig.app.router.path.removeLast()
            }
            rig.ports.finish(0, opened: false)
            let reply = try await rig.waitReplies(1)[0]
            XCTAssertNotEqual(reply.code, BridgeCode.ok, "returns=\(returns)")
            XCTAssertTrue(rig.shown.isEmpty, "returns=\(returns)")
            rig.close()
        }
    }

    /// 被盖住的页面不能打开客服；回到前台后重新点可以。
    func testCoveredPageCannotOpenUntilItIsFrontAgain() async throws {
        let rig = try await rig()
        rig.app.router.open(RouteRequest(route: "Settings", from: .inApp))
        try await rig.tap()
        let refused = try await rig.waitReplies(1)[0]
        XCTAssertNotEqual(refused.code, BridgeCode.ok)
        rig.app.router.path.removeLast()
        await settle()
        XCTAssertEqual(rig.ports.attempts, [], "返回后不补开")
        XCTAssertTrue(rig.shown.isEmpty)
        try await rig.tap()
        await rig.waitAttempt()
        rig.ports.finish(0, opened: true)
        let reply = try await rig.waitReplies(2)[1]
        XCTAssertEqual(reply.opened, true)
    }

    func testClosedPageDropsLateFailure() async throws {
        let rig = try await rig()
        try await rig.tap()
        await rig.waitAttempt()
        rig.app.router.close(rig.page)
        rig.ports.finish(0, opened: false)
        await settle()
        XCTAssertTrue(rig.app.router.path.isEmpty)
        XCTAssertEqual(rig.controller.host?.inFlightCount, 0)
        XCTAssertTrue(rig.shown.isEmpty)
    }

    /// 同一容器换了文档：结果不交给新文档，也不弹提示；新文档自己点仍可用。
    func testNewDocumentDoesNotInheritTheAttempt() async throws {
        let rig = try await rig()
        try await rig.tap()
        await rig.waitAttempt()
        try await rig.load("/help/next")
        rig.ports.finish(0, opened: false)
        await settle()
        let inherited = try await rig.replies()
        XCTAssertTrue(inherited.isEmpty, "新文档收到了旧回包 \(inherited.map { ($0.id, $0.code) })")
        XCTAssertTrue(rig.shown.isEmpty)
        try await rig.tap()
        await waitUntil("新文档点不开客服") { rig.ports.attempts.count == 2 }
        rig.ports.finish(1, opened: true)
        let reply = try await rig.waitReplies(1)[0]
        XCTAssertEqual(reply.opened, true)
    }

    // MARK: - 同意、账号与只读

    func testWithdrawnConsentOrAccountSwitchDropsLateFailure() async throws {
        for withdraws in [true, false] {
            let rig = try await rig()
            try await rig.tap()
            await rig.waitAttempt()
            if withdraws {
                rig.app.routing.privacy.withdraw()
                XCTAssertNotEqual(rig.app.routing.privacy.routerPrivacy, .consented)
            } else {
                try rig.app.switchAccount(to: "user-b")
            }
            rig.ports.finish(0, opened: false)
            await settle()
            XCTAssertTrue(rig.shown.isEmpty, "withdraws=\(withdraws)")
            XCTAssertEqual(rig.ports.attempts.count, 1)
            rig.close()
        }
    }

    func testBasicModeAndReadonlyPageDoNotOpen() async throws {
        for basic in [true, false] {
            let rig = try await rig(
                account: basic ? nil : "user-a", decision: basic ? "basic_mode" : "consented", readonlyPage: !basic
            )
            try await rig.tap()
            let reply = try await rig.waitReplies(1)[0]
            XCTAssertNotEqual(reply.code, BridgeCode.ok, "basic=\(basic)")
            XCTAssertEqual(rig.ports.attempts, [], "basic=\(basic)")
            XCTAssertTrue(rig.shown.isEmpty, "basic=\(basic)")
            rig.close()
        }
    }

    func testRemotelyDisabledMethodIsHiddenAndRefused() async throws {
        let rig = try await rig(disabled: ["cs.open"])
        let declared = try await rig.declaresCustomerService()
        XCTAssertEqual(declared, false)
        try await rig.tap()
        let reply = try await rig.waitReplies(1)[0]
        XCTAssertEqual(reply.code, BridgeCode.notAllowed)
        XCTAssertEqual(reply.data?["reason"] as? String, BridgeOutcome.methodDisabledReason)
        XCTAssertEqual(rig.ports.attempts, [])
    }
}

/// `CustomerServiceEntry.openForBridge(from:isCurrent:)`：仍在场且未作废才展示失败。
@MainActor
final class CustomerServiceEntryBridgeTests: XCTestCase {
    private func attempt(
        isCurrent: @escaping @MainActor () -> Bool, beforeFailure: @MainActor (CustomerServiceEntry) -> Void = { _ in }
    ) async -> CustomerServiceEntry {
        let ports = CsBridgePorts(kf: { MeSamples.kf }, wechat: { "unknown" })
        let entry = CustomerServiceEntry(ports: ports)
        let task = Task { await entry.openForBridge(from: "Help", isCurrent: isCurrent) }
        await waitUntil("没有尝试打开") { ports.attempts == [MeSamples.kf] }
        beforeFailure(entry)
        ports.finish(0, opened: false)
        let opened = await task.value
        XCTAssertFalse(opened)
        return entry
    }

    func testFailureIsShownOnlyWhileCurrent() async {
        let shown = await attempt(isCurrent: { true })
        XCTAssertEqual(shown.sheet?.decision.sheetRaw, CsEntryDecision.openFailed)
        XCTAssertEqual(shown.sheet?.fromRoute, "Help")

        let page = CsBridgePresence()
        let left = await attempt(isCurrent: { page.current }, beforeFailure: { _ in page.current = false })
        XCTAssertNil(left.sheet, "已离开发起页")

        let invalidated = await attempt(isCurrent: { true }, beforeFailure: { $0.invalidate() })
        XCTAssertNil(invalidated.sheet, "入口已作废")
    }

    /// 原有调用方不传 isCurrent，行为不变。
    func testDefaultKeepsExistingCallers() async {
        let ports = CsBridgePorts(kf: { MeSamples.kf }, wechat: { "no" })
        let entry = CustomerServiceEntry(ports: ports)
        let opened = await entry.openForBridge(from: "Help")
        XCTAssertFalse(opened)
        XCTAssertEqual(entry.sheet?.decision.sheetRaw, CsEntryDecision.wechatMissing)
        XCTAssertEqual(ports.attempts, [])
    }
}

@MainActor
private final class CsBridgePresence {
    var current = true
}
