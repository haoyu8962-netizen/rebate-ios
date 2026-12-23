@testable import Couli
import Router
import XCTest

extension ClipboardWiringTests {
    func testAgentGuestInviteRequiresConfirmationAndNeverUsesProductLookup() throws {
        let fixture = make()
        fixture.clipboard.sceneActive()
        fixture.routing.router.open(RouteRequest(route: "AgentChat", from: .inApp))
        let receive = try XCTUnwrap(fixture.clipboard.beginAgentLookup())
        receive("邀请码 k7m2qx 快来")
        let result = try XCTUnwrap(fixture.clipboard.result)
        XCTAssertEqual(result.origin, AppClipboard.agentOrigin)
        XCTAssertEqual(fixture.clipboard.parseCount, 0)
        XCTAssertTrue(fixture.api.bodies.isEmpty)
        guard case let .inviteConfirm(code) = result.kind else { return XCTFail("应先在本机确认邀请") }
        XCTAssertEqual(code, "K7M2QX")
    }

    func testAgentPasteNeverSendsPlainTextOrAnEmptyPaste() throws {
        let fixture = make()
        fixture.clipboard.sceneActive()
        XCTAssertNil(fixture.clipboard.beginAgentLookup())
        fixture.routing.router.open(RouteRequest(route: "AgentChat", from: .inApp))
        for input in ["普通文本", " ", nil] {
            let receive = try XCTUnwrap(fixture.clipboard.beginAgentLookup())
            receive(input)
            guard case .unrecognized = fixture.clipboard.result?.kind else { return XCTFail("expected a local notice") }
            XCTAssertEqual(fixture.clipboard.result?.origin, AppClipboard.agentOrigin)
            XCTAssertEqual(fixture.clipboard.parseCount, 0)
            XCTAssertTrue(fixture.api.bodies.isEmpty)
        }
    }

    func testAgentPasteShowsResultHereAndRejectsDeliveryAfterTabChange() async throws {
        let fixture = make()
        fixture.api.reply = .success(card: true)
        fixture.clipboard.sceneActive()
        fixture.routing.router.open(RouteRequest(route: "AgentChat", from: .inApp))
        let delayed = try XCTUnwrap(fixture.clipboard.beginAgentLookup())
        fixture.routing.router.open(RouteRequest(route: "Home", from: .inApp))
        delayed(link)
        await settle()
        XCTAssertTrue(fixture.api.bodies.isEmpty)
        fixture.routing.router.open(RouteRequest(route: "AgentChat", from: .inApp))
        let receive = try XCTUnwrap(fixture.clipboard.beginAgentLookup())
        receive(link)
        await fixture.clipboard.waitForParse()
        XCTAssertEqual(fixture.api.bodies.count, 1)
        XCTAssertFalse(try XCTUnwrap(fixture.api.bodies.first).contains("复制这段话"))
        XCTAssertEqual(fixture.routing.router.tabRoot.route, "AgentChat")
        XCTAssertTrue(fixture.routing.router.path.isEmpty)
        guard case let .cardList(rows, _) = fixture.clipboard.result?.kind else { return XCTFail("expected cards") }
        XCTAssertEqual(rows.count, 1)
        XCTAssertEqual(rows.first?.card?["product_key"] as? String, "tb:milk")
        XCTAssertEqual(fixture.system.writes, 0)
    }
}
