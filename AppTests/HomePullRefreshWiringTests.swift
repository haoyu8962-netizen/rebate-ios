@testable import Couli
import CouliNetwork
import Foundation
import Generated
import Home
import HomeCore
import SwiftUI
import XCTest

/// X-26：经过 AppHome 的真实文案装配，区分无业务码的下拉失败和服务端明确返回的错误。
@MainActor
final class HomePullRefreshWiringTests: HomeAppTestCase {
    func testNetworkAndInvalidPageUseTheRefreshCopyAndPreserveTheRenderedPage() async throws {
        let port = TestHomePort()
        let fixture = make(port: port)
        await fixture.launch()
        let controller = fixture.controller
        let render = controller.state.render
        XCTAssertEqual(controller.state.sectionIds, ["net"])
        let expected = try XCTUnwrap(DefaultTexts.text("state.timeout"))
        let invalid = Data(#"{"page_key":"home","version":0,"sections":[]}"#.utf8)
        for failure in [
            transport("timeout"), transport("disconnect"), transport("offline"),
            ApiResult.success(data: invalid, traceId: "page-ABC123", idempotencyKey: nil),
        ] {
            let toast = try await pull(failure, port: port, controller: controller)
            XCTAssertEqual(toast.displayMessage, expected)
            XCTAssertEqual(controller.state.render, render)
            XCTAssertEqual(controller.state.sectionIds, ["net"])
            XCTAssertEqual(fixture.lkgVersion(controller.identity), 2)
            controller.consumeToast(toast.id)
            XCTAssertNil(controller.state.toast)
        }
    }

    func testServerErrorsKeepTheirCopyAndTraceSuffixExactlyOnce() async throws {
        let port = TestHomePort()
        let fixture = make(port: port)
        await fixture.launch()
        for code in [30701, 50001, 50401] {
            let result = business(code, trace: "home-business-ABC123")
            let toast = try await pull(result, port: port, controller: fixture.controller)
            let template = try XCTUnwrap(DefaultTexts.text("error.\(code)"))
            XCTAssertEqual(toast.displayMessage, template.replacingOccurrences(of: "{trace6}", with: "ABC123"))
            XCTAssertFalse(toast.displayMessage.contains("home-business-"))
            XCTAssertEqual(toast.displayMessage.contains("ABC123"), code != 30701)
            fixture.controller.consumeToast(toast.id)
        }
    }

    func testMissingOrEmptyServerTraceUsesTheBundledFallbackWithoutPlaceholders() async throws {
        let port = TestHomePort()
        let fixture = make(port: port)
        await fixture.launch()
        for code in [50001, 50401] {
            let fallback = try XCTUnwrap(DefaultTexts.fallback("error.\(code)"))
            for trace: String? in [nil, ""] {
                let toast = try await pull(business(code, trace: trace), port: port, controller: fixture.controller)
                XCTAssertEqual(toast.displayMessage, fallback)
                XCTAssertFalse(toast.displayMessage.contains("{trace6}"))
                fixture.controller.consumeToast(toast.id)
            }
        }
    }

    func testRateLimitKeepsItsOwnTextWhenServerOrLocalGateStopsRefresh() async throws {
        let port = TestHomePort()
        let fixture = make(port: port)
        await fixture.launch()
        let expected = try XCTUnwrap(DefaultTexts.text("error.42901"))
        let server = try await pull(business(42901, trace: "home-ABC123"), port: port, controller: fixture.controller)
        XCTAssertEqual(server.displayMessage, expected)
        XCTAssertTrue(fixture.home.gate.active)
        fixture.controller.consumeToast(server.id)
        let count = port.calls.count
        let local = try await pull(transport("timeout"), port: port, controller: fixture.controller)
        XCTAssertEqual(local.displayMessage, expected)
        XCTAssertEqual(port.calls.count, count)
    }

    /// 保留真实 HomeSduiScreen 和 DS Toast。即便模型的新字段正确，页面仍读旧字段也要失败。
    func testMountedHomeShowsOneRefreshHintThenConsumesIt() async throws {
        try A11yTree.enable(self)
        let expected = try XCTUnwrap(DefaultTexts.text("state.timeout"))
        let port = TestHomePort()
        let fixture = make(port: port)
        await fixture.launch()
        let controller = fixture.controller
        let canvas = A11yCanvas(AnyView(HomeSduiScreen(controller: controller)))
        defer { canvas.close() }
        await canvas.pump()
        XCTAssertNil(controller.state.toast)
        let toast = try await pull(transport("timeout"), port: port, controller: controller)
        let appeared = await canvas.wait { nodes in
            nodes.contains { $0.isElement && $0.label.contains(expected) }
        }
        XCTAssertTrue(appeared, "实际首页没有展示下拉失败提示")
        guard appeared else { return }
        XCTAssertEqual(controller.state.toast?.id, toast.id)
        let labels = A11yTree.nodes(canvas.root).filter(\.isElement).map(\.label)
        XCTAssertEqual(labels.filter { $0.contains(expected) }.count, 1)
        XCTAssertFalse(labels.contains { $0.contains("{trace6}") })
        let dismissed = await canvas.wait { nodes in
            controller.state.toast == nil && !nodes.contains { $0.isElement && $0.label.contains(expected) }
        }
        XCTAssertTrue(dismissed, "轻提示应自行消失并只消费本次提示")
        XCTAssertEqual(controller.state.sectionIds, ["net"])
    }

    private func pull(_ result: ApiResult, port: TestHomePort, controller: HomeController) async throws -> HomeToast {
        port.set(result: result)
        controller.refresh(controller.state.render)
        await controller.whenIdle()
        XCTAssertFalse(controller.state.refreshing)
        XCTAssertNil(controller.state.loadFailed)
        return try XCTUnwrap(controller.state.toast)
    }

    private func transport(_ kind: String) -> ApiResult {
        .transportFailure(kind: kind, httpStatus: nil, idempotencyKey: nil, pendingKeyUnknown: false)
    }

    private func business(_ code: Int, trace: String?) -> ApiResult {
        .failure(code: code, msg: "fixture", data: nil, traceId: trace,
                 effect: ErrorEffect(code: code, kind: .genericError), idempotencyKey: nil)
    }
}
