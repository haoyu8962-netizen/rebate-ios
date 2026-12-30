import BridgeHost
@testable import Couli
import MeCore
import Router
import UIKit
import XCTest

/// 登录是全屏模态，模态里打开的帮助页也要能联系客服：看的是客服页自己是否可见、上面有没有东西，不是窗口里有没有模态。
@MainActor
final class CustomerServiceCoverTests: CustomerServiceBridgeTestCase {
    private func stage(
        _ place: CsCoverStage.Place = .cover(), holdsEntrance: Bool = false
    ) async throws -> CsCoverStage {
        let stage = try await CsCoverStage(rig(account: nil))
        // 后登记的先执行：先收模态，再由 rig 拆窗口。
        addTeardownBlock { @MainActor in stage.close() }
        try await stage.mount(place, holdsEntrance: holdsEntrance)
        return stage
    }

    /// 结束一轮，供同一用例里换下一种摆法。
    private func finish(_ stage: CsCoverStage) {
        stage.close()
        stage.rig.close()
    }

    // MARK: - 没有遮挡的全屏面板

    func testVisibleFullScreenCoverOpensCustomerService() async throws {
        let places: [CsCoverStage.Place] = [
            .cover(pushed: true), .cover(pushed: false), .cover(depth: 2, pushed: true),
        ]
        for place in places {
            let stage = try await stage(place)
            try await stage.tapOpens(replies: 1, "\(place)")
            XCTAssertEqual(stage.rig.ports.attempts, [MeSamples.kf], "\(place)")
            XCTAssertTrue(stage.rig.shown.isEmpty, "\(place)：成功不出半屏")
            XCTAssertNil(stage.front.presentedViewController, "\(place)")
            finish(stage)
        }
    }

    /// 微信打不开：失败半屏弹在面板上面；半屏开着时不再打开，收起后可以重新点。
    func testOpenFailureShowsSheetOverCover() async throws {
        let stage = try await stage()
        let index = try await stage.tapStarts()
        XCTAssertTrue(stage.rig.shown.isEmpty, "结果出来前不出半屏")
        stage.rig.ports.finish(index, opened: false)
        let reply = try await stage.reply(1)
        try await assertSheet(stage, reply, CsEntryDecision.openFailed)

        try await stage.tapIsRefused(replies: 2, "半屏开着")
        try stage.rig.entry.dismiss(XCTUnwrap(stage.rig.entry.sheet).serial)
        await waitUntil("半屏没有收起") { stage.front.presentedViewController == nil }
        await settle()
        try await stage.tapOpens(replies: 3, "半屏收起后")
        XCTAssertEqual(stage.rig.shown.count, 1)
    }

    func testMissingWechatShowsSheetOverCover() async throws {
        let stage = try await stage()
        stage.rig.app.system.wechat = "no"
        try await stage.rig.tap()
        let reply = try await stage.reply(1)
        try await assertSheet(stage, reply, CsEntryDecision.wechatMissing)
        XCTAssertEqual(stage.rig.ports.attempts, [])
    }

    private func assertSheet(
        _ stage: CsCoverStage, _ reply: CsBridgeReply, _ kind: String, file: StaticString = #filePath,
        line: UInt = #line
    ) async throws {
        XCTAssertEqual(reply.code, BridgeCode.ok, file: file, line: line)
        XCTAssertEqual(reply.opened, false, file: file, line: line)
        XCTAssertEqual(stage.rig.shown.map(\.decision.sheetRaw), [kind], file: file, line: line)
        _ = try XCTUnwrap(stage.rig.entry.sheet, "失败要有半屏", file: file, line: line)
        await waitUntil("半屏没有真的弹在面板上", file: file, line: line) {
            guard let sheet = stage.front.presentedViewController else { return false }
            return !sheet.isBeingPresented && sheet.viewIfLoaded?.window === stage.window
        }
    }

    // MARK: - 上面还有东西

    /// 面板又被盖住：拒绝，也不在遮挡物上面再弹东西；遮挡收起后重新点可以，之前的点击不补做。
    func testCoveredCoverIsRefusedUntilUncovered() async throws {
        try await checkCovered(.cover())
    }

    /// 对照：客服页就在窗口根部、被模态盖住。放开全屏面板时不能把这种情况一起放开。
    func testPageUnderModalIsRefusedUntilUncovered() async throws {
        try await checkCovered(.root)
    }

    private func checkCovered(_ place: CsCoverStage.Place) async throws {
        let stage = try await stage(place)
        var replies = 0
        for kind in CsCoverModal.allCases {
            let modal = kind.make()
            await stage.cover(with: modal)
            replies += 1
            try await stage.tapIsRefused(replies: replies, "\(kind)")
            XCTAssertTrue(stage.front.presentedViewController === modal, "\(kind)：遮挡物还在")
            XCTAssertNil(modal.presentedViewController, "\(kind)：不能越过遮挡物")
            await stage.uncover()
            replies += 1
            try await stage.tapOpens(replies: replies, "\(kind) 收起后")
        }
        XCTAssertEqual(stage.rig.ports.attempts.count, CsCoverModal.allCases.count)
        XCTAssertTrue(stage.rig.shown.isEmpty)
    }

    /// 等结果时被盖住：迟到的失败不弹在遮挡物上。
    func testLateFailureIsDroppedWhenCoverGetsCovered() async throws {
        for kind in CsCoverModal.allCases {
            let stage = try await stage()
            let index = try await stage.tapStarts("\(kind)")
            let modal = kind.make()
            await stage.cover(with: modal)
            stage.rig.ports.finish(index, opened: false)
            let reply = try await stage.reply(1)
            XCTAssertNotEqual(reply.code, BridgeCode.ok, "\(kind)")
            await settle()
            XCTAssertTrue(stage.rig.shown.isEmpty, "\(kind)")
            XCTAssertNil(modal.presentedViewController, "\(kind)")
            finish(stage)
        }
    }

    // MARK: - 转场

    func testEnteringCoverIsRefusedUntilSettled() async throws {
        let stage = try await stage(holdsEntrance: true)
        try await stage.tapIsRefused(replies: 1, "进场中")
        await stage.finishEntrance()
        XCTAssertEqual(stage.rig.ports.attempts, [], "进场结束不补开")
        try await stage.tapOpens(replies: 2, "进场结束后")
    }

    /// 退场中与退场后：在途的失败不弹，新的点击也不打开。路由没变，只看面板本身。
    func testLeavingCoverDropsLateFailureAndNewTaps() async throws {
        let stage = try await stage()
        let index = try await stage.tapStarts()
        await stage.beginDismissal()
        stage.rig.ports.finish(index, opened: false)
        let reply = try await stage.reply(1)
        XCTAssertNotEqual(reply.code, BridgeCode.ok)
        try await stage.tapIsRefused(replies: 2, "退场中")
        await stage.finishDismissal()
        try await stage.tapIsRefused(replies: 3, "退场后")
        XCTAssertTrue(stage.rig.shown.isEmpty)
    }

    // MARK: - 隐藏与旧页面

    /// WebView 自己或整块面板隐藏时都不可见；重新显示后可以再点。
    func testHiddenCoverIsRefusedUntilShown() async throws {
        let stage = try await stage()
        let targets: [(String, UIView)] = [("页面", stage.rig.controller.webView), ("面板", stage.front.view)]
        var replies = 0
        for (label, view) in targets {
            view.isHidden = true
            replies += 1
            try await stage.tapIsRefused(replies: replies, "\(label)隐藏")
            view.isHidden = false
            await settle()
            replies += 1
            try await stage.tapOpens(replies: replies, "\(label)重新显示")
        }
        XCTAssertTrue(stage.rig.shown.isEmpty)
    }

    /// 登录完成清栈，或重新打开了另一次登录与帮助：上一页迟到的失败不能冒到新页面上。
    func testOldCoverPageDropsLateFailure() async throws {
        let nextPaths: [[RouteDestination]] = [
            [], [RouteDestination(route: RoutePolicy.login), RouteDestination(route: "Help")],
        ]
        for path in nextPaths {
            let label = "新栈 \(path.count) 页"
            let stage = try await stage()
            let index = try await stage.tapStarts(label)
            stage.rig.app.router.path = path
            stage.rig.ports.finish(index, opened: false)
            await settle()
            XCTAssertEqual(stage.rig.controller.host?.inFlightCount, 0, label)
            XCTAssertTrue(stage.rig.shown.isEmpty, label)
            XCTAssertNil(stage.front.presentedViewController, label)
            finish(stage)
        }
    }
}
