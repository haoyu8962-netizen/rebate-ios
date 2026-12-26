@testable import Couli
import Foundation
import Generated
import Me
import MeCore
import Router
import XCTest

/// 走正式路由表和设置的实际行回调，确保 1.0.0 能进入注销，且仍受契约和身份约束。
@MainActor
final class LockIos6c97062DeleteAccountGateTests: App13a2TestCase {
    static let route = "DeleteAccount"

    func testLocalAndContractVersionsMustBothPermitDeletion() throws {
        let spec = try XCTUnwrap(Routes.all[Self.route])
        XCTAssertEqual(spec.sinceIOS, "1.0.0")
        XCTAssertEqual(DeleteAccountEntry.sinceIOS, "1.0.0")
        XCTAssertEqual(AppRouting.routeTable[Self.route]?.sinceIOS, "1.0.0")
        XCTAssertNil(AppRouting.gatedSinceIOS(Self.route, spec.withSinceIOS(nil)))
        XCTAssertEqual(AppRouting.gatedSinceIOS(Self.route, spec.withSinceIOS("1.2.0")), "1.2.0")
        XCTAssertEqual(AppRouting.routeTable["Settings"]?.sinceIOS, "1.0.0")
    }

    func testSettingsOpensRegisteredDeletionPageForCurrentMember() async throws {
        let fixture = fixture()
        let settings = try await settings(fixture)
        XCTAssertTrue(fixture.me.availableRoutes().contains(Self.route))
        let rows = settings.model().groups.flatMap(\.rows)
        XCTAssertTrue(rows.contains { $0.id == SettingsItems.idPhone })
        let deletion = try XCTUnwrap(rows.first { $0.id == SettingsItems.idDelete })
        XCTAssertTrue(deletion.clickable)
        XCTAssertEqual(deletion.route, Self.route)
        SettingsActions.make(settings, settings.state).row(deletion)
        let top = try XCTUnwrap(fixture.router.path.last)
        XCTAssertEqual(top.route, Self.route)
        XCTAssertFalse(top.fromForceUpdatePage)
        let page = try XCTUnwrap(fixture.wallet.entry(for: top)?.controller as? MePageHost<DeleteAccountController>)
        XCTAssertEqual(page.controller.identity.source, .settings)
        XCTAssertTrue(sent("POST /v1/me/deletion").isEmpty)
    }

    func testGuestMustLogInAndDoesNotQueueSensitiveAction() {
        let fixture = fixture()
        fixture.routing.sessionSource = { .guest }
        let decision = fixture.router.open(RouteRequest(route: Self.route, from: .inApp))
        XCTAssertEqual(decision.kind, .requireLogin)
        XCTAssertEqual(decision.route, RoutePolicy.login)
        XCTAssertFalse(fixture.router.path.contains { $0.route == Self.route })
        XCTAssertTrue(RoutePolicy.noPendingActionRoutes.contains(Self.route))
    }

    func testForceUpdateEntryPreservesSourceAndUnderlyingScreen() throws {
        let fixture = fixture()
        fixture.router.enterForceUpdate()
        let decision = fixture.router.openFromForceUpdatePage(RouteRequest(route: Self.route, from: .inApp))
        XCTAssertEqual(decision.kind, .open)
        XCTAssertEqual(fixture.router.path.map(\.route), [RoutePolicy.forceUpdate, Self.route])
        let top = try XCTUnwrap(fixture.router.path.last)
        XCTAssertTrue(top.fromForceUpdatePage)
        let page = try XCTUnwrap(fixture.wallet.entry(for: top)?.controller as? MePageHost<DeleteAccountController>)
        XCTAssertEqual(page.controller.identity.source, .forceUpdate)
    }
}
