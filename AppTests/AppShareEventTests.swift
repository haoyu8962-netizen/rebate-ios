@testable import Couli
import CouliNetwork
import Generated
import ProductSearch
import Trade
import XCTest

@MainActor
final class AppShareEventTests: XCTestCase {
    func testOnlyStepAndResultAreReported() {
        func check(_ action: ShareInteraction, _ name: String, _ fields: [String: TrackValue]) {
            let event = AppShare.event(action)
            XCTAssertEqual(event.page, "ProductShare")
            XCTAssertEqual(event.name, name)
            XCTAssertEqual(event.fields, fields)
            XCTAssertTrue(event.missingRequired.isEmpty)
        }
        check(.generated(success: true), "share_generate", ["result": .string("success")])
        check(.generated(success: false), "share_generate", ["result": .string("failed")])
        check(.copied(.fullText), "share_copy", ["kind": .string("full_text")])
        check(.copied(.tpwdOnly), "share_copy", ["kind": .string("tpwd_only")])
        check(.copied(.linkOnly), "share_copy", ["kind": .string("link_only")])
        check(.cancelled(.edit), "share_cancel", ["stage": .string("edit")])
        check(.cancelled(.generate), "share_cancel", ["stage": .string("generate")])
        check(.cancelled(.handoff), "share_cancel", ["stage": .string("handoff")])
    }

    func testHandoffNeverReportsDelivered() {
        let cases: [(ShareHandoffOutcome, String)] = [
            (.completed, "handed_off"), (.failed, "failed"), (.cancelled, "cancelled"),
        ]
        for (status, value) in cases {
            let event = AppShare.event(.handoff(status))
            XCTAssertEqual(event.name, "share_handoff")
            XCTAssertEqual(event.fields, ["handoff_channel": .string("system"), "result": .string(value)])
        }
    }
}

extension AppShareEventTests {
    private final class InertShareAPI: TradeApi {
        func send(_: ApiCall, isValid _: @escaping @Sendable () -> Bool) async -> ApiResult {
            .localReject(reason: LocalRejectReason.callCancelled)
        }

        func send(_: ApiCall, isValid _: @escaping @Sendable () -> Bool,
                  expected _: RequestOwnership?) async -> ApiResult {
            .localReject(reason: LocalRejectReason.callCancelled)
        }
    }

    func testShareStopsOnlyForTheMatchingProductOnTheMatchingPlatform() throws {
        let products = ProductSession()
        let controller = ShareController(
            request: .init(platform: "jd", productKey: "jd:sample"), api: InertShareAPI(),
            images: ShareImageStore(fetch: { _ in Data() }, decode: { _ in nil })
        )
        let subscription = AppShare.observeProduct(controller, products: products, title: "小样")
        defer { subscription.cancel() }
        controller.onRefusal(30121)
        controller.onRefusal(30143)
        XCTAssertNil(products.stop(platform: "jd", productKey: "jd:sample"))
        for (platform, key) in [("taobao", "jd:sample"), ("jd", "jd:other")] {
            products.record(try XCTUnwrap(ProductStop(reason: .offShelf, platform: platform,
                                                      productKey: key, title: nil, duringPurchase: true)))
            XCTAssertEqual(controller.phase, .generating)
        }
        controller.onRefusal(30141)
        let stopped = try XCTUnwrap(products.stop(platform: "jd", productKey: "jd:sample"))
        XCTAssertEqual(stopped.title, "小样")
        XCTAssertEqual(stopped.reason, .offShelf)
        XCTAssertFalse(stopped.duringPurchase)
        XCTAssertEqual(controller.phase, .failed(.refused(code: 30141, reason: nil)))
        products.clear()
        XCTAssertFalse(controller.sessionCurrent)
    }
}
