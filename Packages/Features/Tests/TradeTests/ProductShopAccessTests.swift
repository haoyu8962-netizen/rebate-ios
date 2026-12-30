import CouliNetwork
import Foundation
@testable import Trade
import XCTest

/// 【进店】的前置：登录、补同意、平台授权（BR-ID-02 / 18）；任何一步都不变成购买。
@MainActor
final class ProductShopAccessTests: XCTestCase {
    /// 游客先去登录；登录后的购买恢复不得把进店变成购买。
    func testGuestGoesToLoginAndNeverBuys() async {
        let rig = ProductShopRig()
        rig.base.env.isLoggedIn = false
        rig.base.api.auto = { call in
            call.operationId == ProductShopRig.operation ? TradeFixtures.fail(10001) : nil
        }
        rig.shop.open()
        await eventually("没有进登录") { rig.base.env.opened.map(\.0) == [PurchaseRoutes.login] }
        rig.assertStayed("游客")
        rig.base.env.isLoggedIn = true
        rig.base.controller.resumeAfterLogin()
        await settle()
        XCTAssertEqual(rig.base.opens().count, 0, "不发 openLink")
        XCTAssertEqual(rig.requests.count, 0, "登录后也不自动进店")
        rig.assertStayed("登录后")
        // 游客阶段的 10001 不再生效。下一次点击由下面的成功响应处理。
        rig.base.api.auto = nil
        await rig.tap()
        rig.reply(0, ProductShopFixtures.jump())
        await settle()
        XCTAssertEqual(rig.exits, 1, "回到本页再点照常进店")
    }

    /// 服务端说登录失效：去登录一次；登录回来不补跳，再点是新请求、新键、新账号的归属。
    func testServerLoginRequiredNeedsNewTapAfterLogin() async {
        let rig = ProductShopRig()
        await rig.tapAndReply(TradeFixtures.fail(10001))
        XCTAssertEqual(rig.base.env.opened.map(\.0), [PurchaseRoutes.login])
        XCTAssertFalse(rig.shop.state.busy)
        XCTAssertFalse(rig.prompted)
        rig.background()
        rig.switchIdentity()
        rig.shop.sessionChanged()
        rig.foreground()
        rig.base.controller.resumeAfterLogin()
        await settle()
        XCTAssertEqual(rig.requests.count, 1, "登录后不自动重发")
        rig.assertStayed("登录后")
        rig.assertNoPurchaseTrace("登录后")
        await rig.tap(expecting: 2)
        XCTAssertEqual(Set(rig.requests.compactMap(\.idempotencyKey)).count, 2)
        XCTAssertEqual(rig.base.api.expected(ProductShopRig.operation).last, rig.world.owner)
    }

    func testBasicModeAsksConsentBeforeAnyRequest() async {
        let rig = ProductShopRig()
        rig.base.env.isBasic = true
        rig.shop.open()
        await settle()
        XCTAssertEqual(rig.base.env.consentRequests, 1)
        XCTAssertEqual(rig.base.api.calls.count, 0, "同意之前零请求")
        rig.assertStayed("基本模式")
    }

    /// 授权拦截：弹出并计入与购买共用的次数；第 3 次起不再自动弹、不计数，仍有提示。
    func testAuthRequiredSharesAutoPopCounter() async {
        let taobao = ProductShopFixtures.taobaoAuth()
        let pdd = ProductShopFixtures.pddAuth()
        for (code, platform, data) in [(30101, "taobao", taobao), (30102, "taobao", taobao), (30111, "pdd", pdd)] {
            for used in [0, AuthSheetCounter.maxAutoPops] {
                let rig = ProductShopRig(product: ProductShopFixtures.product(platform: platform))
                for _ in 0..<used {
                    XCTAssertTrue(rig.base.counter.tryAutoPop(platform))
                }
                await rig.tapAndReply(TradeFixtures.fail(code, data))
                let why = "\(code)，已弹 \(used) 次"
                let expected: ProductShopDialog = used == 0 ? .authorize(code) : .retry
                XCTAssertEqual(rig.shop.state.dialog, expected, why)
                XCTAssertEqual(rig.base.counter.count(platform), min(used + 1, AuthSheetCounter.maxAutoPops), why)
                XCTAssertEqual(rig.base.webCode.calls, 0, "\(why)：用户没点去授权")
                XCTAssertEqual(rig.base.opens().count, 0, "\(why)：不发 openLink")
                rig.assertStayed(why)
            }
        }
    }

    /// 站长授权不可用：只提示，不占授权弹出次数。
    func testAuthUnavailableOnlyPrompts() async {
        let rig = ProductShopRig()
        await rig.tapAndReply(TradeFixtures.fail(30101, ["reason": TradeConstants.authUnavailable]))
        XCTAssertEqual(rig.shop.state.toast?.key, "error.30101.auth_unavailable")
        XCTAssertNil(rig.shop.state.dialog)
        XCTAssertEqual(rig.base.counter.count("taobao"), 0)
        XCTAssertEqual(rig.base.webCode.calls, 0)
        rig.assertStayed("auth_unavailable")
        rig.assertNoPurchaseTrace("auth_unavailable")
    }
}
