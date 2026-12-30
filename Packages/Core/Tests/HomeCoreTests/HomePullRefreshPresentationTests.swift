import CouliNetwork
import Foundation
@testable import HomeCore
import XCTest

/// X-26 只改变保留旧页时的下拉提示。旧错误消息和页面状态仍按原契约核对。
@MainActor
final class HomePullRefreshPresentationTests: HomeRigTestCase {
    func testTimeoutKeepsPageAndShowsRefreshHint() async throws {
        try await checkRefreshFailure(HomeKit.timeout)
    }

    func testOfflineKeepsPageAndShowsRefreshHint() async throws {
        try await checkRefreshFailure(HomeKit.offline)
    }

    func testGatewayResponseWithoutEnvelopeIsNotABusinessCode() async throws {
        try await checkRefreshFailure(HomeKit.http500)
    }

    func testInvalidWholePageWithSuccessTraceKeepsTheCurrentPage() async throws {
        let invalid = HomeKit.ok(["page_key": "home", "version": 0, "sections": [] as [Any]])
        try await checkRefreshFailure(invalid)
    }

    func testSuccessfulEnvelopeWithoutPageDataKeepsTheCurrentPage() async throws {
        try await checkRefreshFailure(.success(data: nil, traceId: "no-page-ABC123", idempotencyKey: nil))
    }

    private func checkRefreshFailure(
        _ result: ApiResult,
        file: StaticString = #filePath,
        line: UInt = #line
    ) async throws {
        try rig.seedLkg(page(5, title: "留在首页的内容"))
        let port = try XCTUnwrap(rig.port)
        port.setPage(result)
        let controller = rig.controller()
        await rig.start(controller)
        XCTAssertNil(controller.state.toast, "冷启动后台取页失败须静默", file: file, line: line)
        XCTAssertEqual(controller.state.source, .lkg, file: file, line: line)
        let render = controller.state.render
        let before = port.pageCalls.count
        controller.refresh(render)
        await controller.whenIdle()
        XCTAssertEqual(port.pageCalls.count, before + 1, file: file, line: line)
        XCTAssertFalse(controller.state.refreshing, file: file, line: line)
        XCTAssertNil(controller.state.loadFailed, file: file, line: line)
        XCTAssertEqual(controller.state.render, render, file: file, line: line)
        XCTAssertEqual(controller.state.source, .lkg, file: file, line: line)
        XCTAssertEqual(controller.state.pageVersion, 5, file: file, line: line)
        XCTAssertEqual(controller.state.section("act_5")?.items.first?.title, "留在首页的内容", file: file, line: line)
        XCTAssertEqual(rig.readLkgVersion(), 5, file: file, line: line)
        let toast = try XCTUnwrap(controller.state.toast, file: file, line: line)
        XCTAssertEqual(toast.message, "error.50001", "原错误消息仍可用于诊断", file: file, line: line)
        XCTAssertEqual(toast.displayMessage, "state.timeout", file: file, line: line)
        controller.consumeToast(toast.id)
        await controller.whenIdle()
        XCTAssertNil(controller.state.toast, file: file, line: line)
    }

    func testRepeatedPullUsesNewIDAndOldDismissalCannotClearNewHint() async throws {
        let controller = await show(page(6))
        let render = controller.state.render
        rig.port?.setPage(HomeKit.timeout)
        controller.refresh(render)
        await controller.whenIdle()
        let first = try XCTUnwrap(controller.state.toast)
        controller.refresh(render)
        await controller.whenIdle()
        let second = try XCTUnwrap(controller.state.toast)
        XCTAssertNotEqual(first.id, second.id)
        XCTAssertEqual(first.displayMessage, "state.timeout")
        XCTAssertEqual(second.displayMessage, "state.timeout")
        controller.consumeToast(first.id)
        XCTAssertEqual(controller.state.toast?.id, second.id)
        controller.consumeToast(second.id)
        XCTAssertNil(controller.state.toast)
        XCTAssertEqual(controller.state.render, render)
        XCTAssertEqual(controller.state.source, .network)
        XCTAssertEqual(rig.readLkgVersion(), 6)
    }

    func testBusinessFailuresPreserveCodeAndOnlyServerErrorsShowTraceSuffix() async throws {
        let controller = await show(page(7))
        let render = controller.state.render
        for code in [30701, 50001, 50401] {
            let result = HomeKit.failure(code, trace: code == 30701 ? nil : "home-request-A7B9C2")
            rig.port?.setPage(result)
            controller.refresh(render)
            await controller.whenIdle()
            let toast = try XCTUnwrap(controller.state.toast)
            let expected = code == 30701 ? "error.30701" : "error.\(code)|trace6=A7B9C2"
            XCTAssertEqual(toast.displayMessage, expected)
            XCTAssertEqual(toast.message, toast.displayMessage)
            XCTAssertEqual(controller.state.render, render)
            XCTAssertEqual(rig.readLkgVersion(), 7)
            controller.consumeToast(toast.id)
        }
    }

    func testRateLimitFromServerAndLocalGateKeepsItsOwnHint() async throws {
        let controller = await show(page(8))
        let render = controller.state.render
        let port = try XCTUnwrap(rig.port)
        port.setPage(HomeKit.failure(42901, retryAfter: "7"))
        controller.refresh(render)
        await controller.whenIdle()
        let first = try XCTUnwrap(controller.state.toast)
        XCTAssertEqual(first.displayMessage, "error.42901")
        XCTAssertTrue(controller.state.refreshDisabled)
        XCTAssertEqual(rig.gate.remainingMillis, 7000)
        let count = port.pageCalls.count
        controller.consumeToast(first.id)
        controller.refresh(render)
        await controller.whenIdle()
        XCTAssertEqual(port.pageCalls.count, count)
        XCTAssertEqual(controller.state.toast?.displayMessage, "error.42901")
        XCTAssertFalse(controller.state.refreshing)
        XCTAssertEqual(controller.state.render, render)
    }

    func testForcedUpdateIsNotReplacedByNetworkHint() async {
        let controller = await show(page(9))
        let render = controller.state.render
        rig.port?.setPage(HomeKit.failure(10405))
        controller.refresh(render)
        await controller.whenIdle()
        XCTAssertEqual(rig.forceUpdates, 1)
        XCTAssertNotEqual(controller.state.toast?.displayMessage, "state.timeout")
        XCTAssertFalse(controller.state.refreshing)
        XCTAssertEqual(controller.state.render, render)
    }
}
