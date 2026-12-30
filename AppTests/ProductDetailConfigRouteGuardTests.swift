@testable import Couli
import CouliNetwork
import Foundation
import Product
import ProductSearch
import Router
import SwiftUI
import XCTest

/// 商品反馈与 JD PLUS 说明：开关、隐私、会话、凭据可读性经真实 `AppSearch.productPage` 落到页面上。
/// 控制器自身的草稿、幂等键与报错规则见 SearchTests/ProductFeedback*，这里不重复。
@MainActor
final class ProductDetailConfigRouteGuardTests: ProductDetailRouteCase {
    private static let on: [String: Any] = ["product_feedback": true]

    /// 在这份反馈上填好内容，停在可提交的编辑态。
    private func fill(
        _ feedback: ProductFeedbackController, note: String = "draft-A",
        file: StaticString = #filePath, line: UInt = #line
    ) {
        feedback.open(DetailRouteScene.card())
        feedback.select(.price)
        feedback.setNote(note)
        XCTAssertEqual(feedback.state, .editing, "前提：正在编辑", file: file, line: line)
        XCTAssertTrue(feedback.canSubmit, "前提：可提交", file: file, line: line)
    }

    /// 旧编辑作废：内容清空、收起、再点再写都无效，也没有新请求。
    private func assertDead(
        _ feedback: ProductFeedbackController, _ scene: DetailRouteScene, sent: Int = 0, _ why: String,
        file: StaticString = #filePath, line: UInt = #line
    ) async {
        XCTAssertFalse(feedback.isPresented, "\(why)：半屏收起", file: file, line: line)
        feedback.open(DetailRouteScene.card())
        feedback.select(.other)
        feedback.setNote("late")
        feedback.submit()
        await authResetDrain()
        XCTAssertEqual(feedback.state, .idle, "\(why)：不能再打开", file: file, line: line)
        XCTAssertEqual(feedback.note, "", "\(why)：旧说明已清", file: file, line: line)
        XCTAssertNil(feedback.reason, "\(why)：旧原因已清", file: file, line: line)
        XCTAssertEqual(scene.feedbackRequests.count, sent, "\(why)：没有新请求", file: file, line: line)
    }

    // MARK: - 开关

    func testFeedbackIsClosedUntilServerExplicitlySendsTrue() async throws {
        let scene = makeScene()
        let (_, page) = try scene.openDetail()
        XCTAssertNil(page.feedback, "包内配置没有这个开关：缺省关闭")
        let closed: [(String, [String: Any])] = [
            ("缺键", [:]), ("false", ["product_feedback": false]), ("字符串", ["product_feedback": "true"]),
            ("数字", ["product_feedback": 1]), ("null", ["product_feedback": NSNull()]),
        ]
        for (name, flags) in closed {
            try await scene.deliver(flags)
            XCTAssertNil(page.feedback, "\(name)：不算明确开启")
        }
        try await scene.deliver(Self.on)
        let feedback = try XCTUnwrap(page.feedback, "已打开的页面随配置开放，不必重进")
        XCTAssertTrue(feedback.canOpen(DetailRouteScene.card()))
        XCTAssertEqual(feedback.state, .idle, "只给入口，不自动弹出")
        XCTAssertTrue(scene.feedbackRequests.isEmpty)
    }

    func testDisablingDropsTheDraftAndReenablingStartsEmpty() async throws {
        let scene = makeScene()
        try await scene.deliver(Self.on)
        let (_, page) = try scene.openDetail()
        let old = try XCTUnwrap(page.feedback, "开关已开时进页即有入口")
        fill(old)
        try await scene.deliver(["product_feedback": false])
        XCTAssertNil(page.feedback, "停用后入口消失")
        await assertDead(old, scene, "停用")
        try await scene.deliver(Self.on)
        let fresh = try XCTUnwrap(page.feedback, "恢复后能重新进入")
        XCTAssertFalse(fresh === old, "不复用已作废的那一份")
        XCTAssertEqual(fresh.note, "")
        fill(fresh, note: "draft-new")
        await assertDead(old, scene, "恢复后的旧编辑")
        XCTAssertEqual(fresh.note, "draft-new", "旧编辑的迟到操作不影响新表单")
    }

    func testDisablingCancelsTheRequestInFlight() async throws {
        let scene = makeScene()
        try await scene.deliver(Self.on)
        let (_, page) = try scene.openDetail()
        let old = try XCTUnwrap(page.feedback)
        fill(old)
        old.submit()
        XCTAssertEqual(old.state, .submitting)
        await AppStubProtocol.waitUntilHeld()
        XCTAssertEqual(scene.feedbackRequests.count, 1)
        try await scene.deliver(["product_feedback": false])
        await authResetWait { AppStubProtocol.wasCancelled }
        XCTAssertTrue(AppStubProtocol.wasCancelled, "在途提交被取消")
        await assertDead(old, scene, sent: 1, "提交中停用")
    }

    func testUnrelatedConfigAndSameSessionSyncKeepTheDraft() async throws {
        let scene = makeScene()
        try await scene.deliver(Self.on)
        let (_, page) = try scene.openDetail()
        let feedback = try XCTUnwrap(page.feedback)
        fill(feedback)
        try await scene.deliver(["product_feedback": true, "jd_plus_note": true])
        XCTAssertTrue(page.feedback === feedback, "别的开关变化不换实例")
        scene.rig.fixture.login.host.sessionSynced()
        XCTAssertTrue(page.feedback === feedback, "同一会话的同步不换实例")
        XCTAssertEqual(feedback.state, .editing)
        XCTAssertEqual(feedback.note, "draft-A")
        XCTAssertEqual(feedback.reason, .price)
    }

    // MARK: - 会话

    func testSwitchingAccountDropsTheDraftAndTheNextReportBelongsToTheNewAccount() async throws {
        let scene = makeScene()
        scene.script.setFeedback(.reply(code: 0, data: "{\"feedback_id\":\"fb-1\"}"))
        try await scene.deliver(Self.on)
        let (_, page) = try scene.openDetail()
        let old = try XCTUnwrap(page.feedback)
        fill(old)
        try scene.switchToUserB()
        let fresh = try XCTUnwrap(page.feedback, "换号后仍可反馈")
        XCTAssertFalse(fresh === old)
        XCTAssertEqual(fresh.state, .idle, "新账号看不到旧半屏")
        XCTAssertEqual(fresh.note, "")
        await assertDead(old, scene, "换号")
        fill(fresh, note: "draft-B")
        fresh.submit()
        await authResetWait { fresh.state == .sent }
        XCTAssertEqual(fresh.state, .sent)
        XCTAssertEqual(scene.feedbackRequests.count, 1)
        XCTAssertEqual(scene.feedbackRequests.last?.header("Authorization")?.hasSuffix("at-b"), true)
    }

    func testGuestWhoConsentedCanReportWithoutTheFormerAccount() async throws {
        let scene = makeScene()
        scene.script.setFeedback(.reply(code: 0, data: "{\"feedback_id\":\"fb-2\"}"))
        try await scene.deliver(Self.on)
        let (_, page) = try scene.openDetail()
        let member = try XCTUnwrap(page.feedback)
        fill(member)
        scene.signOut()
        let guest = try XCTUnwrap(page.feedback, "已同意隐私的访客也开放")
        XCTAssertFalse(guest === member)
        await assertDead(member, scene, "退出登录")
        fill(guest, note: "guest-note")
        guest.submit()
        await authResetWait { guest.state == .sent }
        XCTAssertEqual(guest.state, .sent)
        XCTAssertEqual(scene.feedbackRequests.count, 1)
        XCTAssertNil(scene.feedbackRequests.last?.header("Authorization"), "不带已退出账号的令牌")
    }

    // MARK: - 隐私与凭据

    func testUnreadableCredentialsCloseTheDraftUntilReadableAgain() async throws {
        let scene = makeScene()
        try await scene.deliver(Self.on)
        let (_, page) = try scene.openDetail()
        let old = try XCTUnwrap(page.feedback)
        fill(old)
        scene.gate.readable = false
        // 还没有任何通知时，提交前的核对就要拦住。
        XCTAssertFalse(old.canSubmit)
        old.submit()
        await assertDead(old, scene, "凭据不可读")
        scene.rig.fixture.login.host.sessionSynced()
        XCTAssertNil(page.feedback, "不可读期间没有入口")
        scene.gate.readable = true
        scene.rig.fixture.login.host.sessionSynced()
        let fresh = try XCTUnwrap(page.feedback, "恢复可读后能重新进入")
        XCTAssertFalse(fresh === old)
        XCTAssertEqual(fresh.note, "")
        XCTAssertTrue(fresh.canOpen(DetailRouteScene.card()))
    }

    /// 撤回同意会清栈，之后在基本模式里新建的页面没有入口，重新同意后同一页开放。
    func testWithdrawingConsentClosesFeedbackAndConsentingAgainOpensItForGuest() async throws {
        let scene = makeScene()
        let privacy = scene.rig.fixture.privacy
        try await scene.deliver(Self.on)
        let (_, page) = try scene.openDetail()
        let old = try XCTUnwrap(page.feedback)
        fill(old)
        privacy.withdraw()
        XCTAssertEqual(privacy.state.decision, .basicMode)
        XCTAssertNil(page.feedback)
        await assertDead(old, scene, "撤回同意")
        XCTAssertTrue(scene.router.path.isEmpty, "前提：撤回清栈")
        // 基本模式仍可看商品（RoutePolicy.basicModeRoutes），只是没有反馈入口。
        let (destination, basic) = try scene.openDetail()
        XCTAssertNil(basic.feedback, "基本模式不开放")
        privacy.requestFullFunction()
        XCTAssertNil(basic.feedback, "弹出同意说明还不算同意")
        privacy.agree()
        XCTAssertEqual(privacy.state.decision, .consented, "前提：清理已完成、重新同意生效")
        XCTAssertEqual(scene.router.path.last?.id, destination.id, "前提：页面仍在")
        let feedback = try XCTUnwrap(basic.feedback, "同意后同一页开放")
        XCTAssertTrue(feedback.canOpen(DetailRouteScene.card()))
        XCTAssertNil(page.feedback, "已出栈的旧页面不恢复")
    }

    func testLeavingThePageEndsFeedbackForGood() async throws {
        let scene = makeScene()
        try await scene.deliver(Self.on)
        let (_, page) = try scene.openDetail()
        let old = try XCTUnwrap(page.feedback)
        fill(old)
        page.onBack()
        XCTAssertTrue(scene.router.path.isEmpty, "前提：真正出栈")
        await assertDead(old, scene, "离开页面")
        try await scene.deliver(["product_feedback": false])
        try await scene.deliver(Self.on)
        scene.rig.fixture.login.host.sessionSynced()
        XCTAssertNotEqual(page.feedback?.canOpen(DetailRouteScene.card()), true, "出栈的页面不随配置恢复")
    }

    // MARK: - 真实界面

    /// 半屏打开时被停用：入口所在的视图随之移除，页面不能停在「仍有商品弹层」，否则购买与进店会一直不可点。
    func testDisablingWhileTheSheetIsOpenReleasesShopAndPurchase() async throws {
        try A11yTree.enable(self)
        let scene = makeScene()
        try await scene.deliver(Self.on)
        let (_, page) = try scene.openDetail()
        let canvas = A11yCanvas(AnyView(ProductDetailScreen(config: page)), height: 1800)
        defer { canvas.close() }
        let shown = await canvas.wait { $0.contains { $0.id == "product.feedback.entry" && $0.isElement } }
        XCTAssertTrue(shown, "前提：反馈入口可见")
        let entry = try XCTUnwrap(A11yTree.elements(canvas.root).first { $0.id == "product.feedback.entry" })
        XCTAssertTrue(A11yTree.activate(entry))
        await canvas.pump(1)
        XCTAssertEqual(page.feedback?.isPresented, true, "前提：半屏已打开")
        XCTAssertTrue(page.presentingProductSheet, "前提：页面记着有弹层")
        XCTAssertEqual(page.shop?.canTap, false, "反馈盖着时不能进店")
        try await scene.deliver(["product_feedback": false])
        _ = await canvas.wait(3) { _ in !page.presentingProductSheet }
        XCTAssertNil(A11yTree.node("product.feedback.entry", in: canvas.root))
        XCTAssertFalse(page.presentingProductSheet, "半屏已随停用消失，弹层标记要复位")
        XCTAssertEqual(page.shop?.canTap, true, "进店恢复可点")
        page.onBuyIntent(DetailRouteScene.card())
        await authResetWait { !scene.buyRequests.isEmpty }
        XCTAssertEqual(scene.buyRequests.count, 1, "购买恢复可点")
    }

    func testJDPlusNoteFollowsTheConfigOnlyOnJDProducts() async throws {
        try A11yTree.enable(self)
        let identifier = "product.jdPlusNote"
        for (platform, visible) in [("jd", true), ("taobao", false)] {
            let scene = makeScene()
            let (_, page) = try scene.openDetail(platform)
            let canvas = A11yCanvas(AnyView(ProductDetailScreen(config: page)), height: 1800)
            defer { canvas.close() }
            let loaded = await canvas.wait { $0.contains { $0.id == "product.header" } }
            XCTAssertTrue(loaded, "\(platform) 前提：商品卡可见")
            XCTAssertFalse(page.showJDPlusNote, "\(platform)：缺省关闭")
            XCTAssertNil(A11yTree.node(identifier, in: canvas.root), platform)
            for enabled in [true, false, true] {
                try await scene.deliver(["jd_plus_note": enabled])
                XCTAssertEqual(page.showJDPlusNote, enabled, "\(platform)：已打开的页面随配置变化")
                await canvas.pump()
                XCTAssertEqual(
                    A11yTree.node(identifier, in: canvas.root) != nil, enabled && visible,
                    "\(platform)：开关 \(enabled)"
                )
            }
            try await scene.deliver(["jd_plus_note": "true"])
            XCTAssertFalse(page.showJDPlusNote, "\(platform)：不是布尔值按关闭")
            XCTAssertNil(page.feedback, "\(platform)：两个开关互不影响")
        }
    }
}
