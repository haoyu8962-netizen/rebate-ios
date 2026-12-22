@testable import Couli
import CryptoKit
import Foundation
import Generated
import Router
import XCTest

/// APP-13s App 接线：ProductShare 页面处理器登记；路由可用性覆盖只在点名时把 since.ios 为 null 的 ProductShare 当作可用（没点名与 Release
/// 同口径：守卫给升级提示、详情不画【分享赚】）；分享假服务的两张测试图与任务给的原图逐字节相同、按地址回答。
@MainActor
final class ShareDebugFixtureTests: XCTestCase {
    private func state(_ session: SessionState) -> GuardState {
        GuardState(
            privacyState: .consented, updateState: .ok, sessionState: session, environmentSettled: true,
            appVersion: AppRouting.appVersion, isDebugBuild: true
        )
    }

    private func decide(_ routes: [String: RouteSpec], _ session: SessionState) -> GuardDecision {
        let request = RouteRequest(
            route: AppShare.route, values: ["platform": .string("taobao"), "product_key": .string("tb:milk")],
            from: .inApp
        )
        return EntryGuard.decide(request: request, state: state(session), routes: routes)
    }

    func testProductShareHasAPageAndStaysUnreleasedWithoutTheOverride() {
        XCTAssertNotNil(RouteViewRegistry.builders[AppShare.route], "ProductShare 已接页面")
        XCTAssertNil(Routes.all[AppShare.route]?.sinceIOS, "契约 since.ios 仍为 null（本单不改契约）")
        var table = Routes.all
        DebugRouteAvailability.apply(&table, requested: [])
        XCTAssertEqual(decide(table, .phoneBound).kind, .upgrade, "没点名：与 Release 同口径给升级提示")
        XCTAssertFalse(AppShare.available(routes: table), "没点名：详情不画【分享赚】")
    }

    func testOverrideMakesProductShareAvailableAndKeepsPrerequisites() {
        var table = Routes.all
        DebugRouteAvailability.apply(&table, requested: [AppShare.route, "ShareHub", "NoSuchRoute"])
        XCTAssertEqual(table[AppShare.route]?.sinceIOS, DebugRouteAvailability.overriddenSince)
        XCTAssertNil(table["ShareHub"]?.sinceIOS, "本端没有页面的路由不覆盖（不落占位页）")
        XCTAssertNil(table["NoSuchRoute"])
        XCTAssertTrue(AppShare.available(routes: table), "覆盖后详情画【分享赚】")
        XCTAssertEqual(decide(table, .phoneBound).kind, .open, "已登录、已绑手机：放行")
        XCTAssertEqual(decide(table, .guest).kind, .requireLogin, "auth=phone：游客先登录")
        XCTAssertEqual(decide(table, .loggedIn).kind, .requireBindPhone, "auth=phone：没绑手机先绑")
    }

    func testFixtureImagesMatchTheTaskFixturesByteForByte() {
        func prefix(_ data: Data) -> String {
            SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined().prefix(12).description
        }
        XCTAssertEqual(prefix(DebugFakeShareFixtures.redCircle), "eb04c4cab21a", "红底圆圈「1」")
        XCTAssertEqual(prefix(DebugFakeShareFixtures.blueTriangle), "527eae3d4701", "蓝底三角「2」")
        XCTAssertEqual(DebugFakeShare.image(path: DebugFakeShare.imagePaths[0]), DebugFakeShareFixtures.redCircle)
        XCTAssertNil(DebugFakeShare.image(path: "/other.png"))
    }

    /// 夹具物料：淘宝样例，图片顺序 [红, 蓝]，poster_url null，copy.parts 全返回、include_default 全选。
    func testFixtureMaterialsAreTaobaoSampleWithTwoOrderedImages() throws {
        let object = try XCTUnwrap(
            JSONSerialization.jsonObject(with: Data(DebugFakeShare.materials(3).utf8)) as? [String: Any]
        )
        let images = (object["images"] as? [[String: Any]])?.compactMap { $0["url"] as? String }
        XCTAssertEqual(images, DebugFakeShare.imagePaths.map { "https://\(DebugFakeShare.imageHost)\($0)" })
        XCTAssertTrue(object["poster_url"] is NSNull)
        XCTAssertEqual(object["tpwd"] as? String, "₤DBG3Share₤")
        let copy = try XCTUnwrap(object["copy"] as? [String: Any])
        XCTAssertEqual(copy["include_default"] as? [String],
                       ["title", "price_line", "pre_coupon_line", "coupon_line", "tpwd_line"])
    }
}
