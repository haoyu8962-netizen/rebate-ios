@testable import Couli
import Foundation
import Login
import MeCore
import Router
import XCTest

/// BR-INV-04：经真实深链解析、统一入口、会话和用户资料分流。任何分支都不自动提交绑定。
final class InviteLinkWiringTests: MeTestCase {
    private func handle(_ code: String, in fixture: MeAppFixture) async throws {
        let url = try XCTUnwrap(URL(string: "couli-debug://r/InviteLink?code=" + code))
        fixture.routing.handle(url: url)
        await settle()
        XCTAssertTrue(requests("POST", "/v1/me/inviter").isEmpty)
        XCTAssertFalse(fixture.router.path.contains { $0.route == "InviteLink" || $0.route == nil })
    }

    private func eligibleMember(until deadline: String = "2099-01-01T00:00:00+08:00") async throws -> MeAppFixture {
        let data = Data(MeSamples.me(inviter: false).utf8)
        var me = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        me["invite_backfill"] = ["eligible": true, "deadline_at": deadline] as [String: Any]
        let encoded = try JSONSerialization.data(withJSONObject: me)
        script.ok("GET /v1/me", try XCTUnwrap(String(data: encoded, encoding: .utf8)))
        let fixture = make()
        _ = await loadedTab(fixture)
        return fixture
    }

    func testGuestPrefillIsReplaceableAndLoginIsNotStacked() async throws {
        let fixture = make(account: nil)
        try await handle("k7m2qx", in: fixture)
        XCTAssertEqual(fixture.router.path.last?.route, "Login")
        XCTAssertEqual(fixture.login.pendingInvite.peek(), "K7M2QX")
        try await handle("ABCDEFG", in: fixture)
        XCTAssertEqual(fixture.login.pendingInvite.peek(), "K7M2QX")
        try await handle("ABCD23", in: fixture)
        XCTAssertEqual(fixture.login.pendingInvite.peek(), "ABCD23")
        XCTAssertEqual(fixture.router.path.count, 1)
        XCTAssertTrue(fixture.router.path.last?.params.isEmpty == true)
        XCTAssertTrue(requests("GET", "/v1/me").isEmpty)
    }

    func testBasicModeAndUndecidedDoNotKeepInviteForLater() async throws {
        for decision in ["basic_mode", "undecided"] {
            let fixture = make(account: nil, decision: decision)
            try await handle("K7M2QX", in: fixture)
            XCTAssertNil(fixture.login.pendingInvite.peek())
            XCTAssertTrue(fixture.router.path.isEmpty)
            XCTAssertFalse(fixture.router.hasPendingLaunchIntent)
        }
    }

    func testMemberPrefillIsOneUseAndCodeIsNotARouteParameter() async throws {
        let fixture = try await eligibleMember()
        try await handle("K7M2QX", in: fixture)
        let page = try XCTUnwrap(fixture.router.path.last)
        XCTAssertEqual(page.route, "InviteBackfill")
        XCTAssertTrue(page.params.isEmpty)
        XCTAssertNil(fixture.login.pendingInvite.peek())
        XCTAssertEqual(fixture.me.consumeInvitePrefill(page.id), "K7M2QX")
        XCTAssertNil(fixture.me.consumeInvitePrefill(page.id))
    }

    func testInvalidAndSelfAreIgnoredAndWrongEntryCannotTriggerInvite() async throws {
        let fixture = try await eligibleMember()
        try await handle("k7m3qx", in: fixture)
        try await handle("000000", in: fixture)
        fixture.router.open(RouteRequest(route: "InviteLink", values: ["code": .string("K7M2QX")], from: .inApp))
        XCTAssertTrue(fixture.router.path.isEmpty)
        XCTAssertEqual(fixture.router.tabRoot.route, "Me")
        XCTAssertNil(fixture.login.pendingInvite.peek())
        XCTAssertTrue(fixture.me.invitePrefills.isEmpty)
    }

    func testPopAndSessionChangeDropUnconsumedPrefill() async throws {
        let fixture = try await eligibleMember()
        try await handle("K7M2QX", in: fixture)
        XCTAssertEqual(fixture.me.invitePrefills.count, 1)
        fixture.router.path = []
        XCTAssertTrue(fixture.me.invitePrefills.isEmpty)
        try await handle("ABCD23", in: fixture)
        let id = try XCTUnwrap(fixture.router.path.last?.id)
        try fixture.switchAccount(to: "user-b")
        XCTAssertNil(fixture.me.consumeInvitePrefill(id))
        fixture.me.syncIdentity()
        XCTAssertTrue(fixture.me.invitePrefills.isEmpty)
        XCTAssertFalse(fixture.router.path.contains { $0.route == "InviteBackfill" })
    }

    func testExpiredRedirectsHomeWithoutSaving() async throws {
        let fixture = try await eligibleMember(until: "2020-01-01T00:00:00+08:00")
        try await handle("K7M2QX", in: fixture)
        XCTAssertEqual(fixture.router.tabRoot.route, "Home")
        XCTAssertTrue(fixture.router.path.isEmpty)
        XCTAssertTrue(fixture.me.invitePrefills.isEmpty)
        XCTAssertNil(fixture.login.pendingInvite.peek())
    }
}
