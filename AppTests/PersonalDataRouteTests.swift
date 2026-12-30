@testable import Couli
import Generated
import Router
import XCTest

@MainActor
final class PersonalDataRouteTests: XCTestCase {
    private let input: [String: JSONValue] = [
        "copy_id": .string("untrusted-copy"),
        "url": .string("https://other.example.test/private"),
        "method": .string("untrusted-method"),
    ]

    private func fixture(_ session: SessionState = .phoneBound) throws -> (Router, MemoryPendingBackend) {
        var routes = Routes.all
        for name in ["DataCopy", "Reverify"] {
            routes[name] = try XCTUnwrap(routes[name]).withSinceIOS("1.0.0")
        }
        let backend = MemoryPendingBackend()
        let state = GuardState(
            privacyState: .consented, updateState: .ok, sessionState: session, environmentSettled: true,
            appVersion: "1.0.0", isDebugBuild: false
        )
        let store = PendingActionStore(backend: backend, clock: { 1_000_000 })
        return (Router(routes: routes, pendingStore: store, state: { state }), backend)
    }

    func testInAppAndCopyPushOnlySendRouteAndDroppedCount() throws {
        for (name, source) in [("DataCopy", RouteSource.push), ("DataCopy", .inApp), ("Reverify", .inApp)] {
            let (router, backend) = try fixture()
            var dropped: [String: Int] = [:]
            router.onParamsDropped = { dropped[$0] = $1 }
            let decision = router.open(RouteRequest(route: name, values: input, from: source))
            XCTAssertEqual(decision.kind, .open)
            XCTAssertEqual(decision.reason, GuardReason.paramsDropped)
            XCTAssertEqual(router.path.last?.route, name)
            XCTAssertEqual(router.path.last?.params, [:])
            XCTAssertEqual(dropped, [name: input.count])
            XCTAssertNil(backend.read())
        }
    }

    func testGuestCopyPendingRouteHasNoPayload() throws {
        let (router, backend) = try fixture(.guest)
        XCTAssertEqual(router.open(RouteRequest(route: "DataCopy", values: input, from: .inApp)).kind, .requireLogin)
        let saved = try XCTUnwrap(backend.read())
        XCTAssertTrue(saved.contains("DataCopy"))
        for fragment in ["copy_id", "untrusted", "private", "method", "example.test"] {
            XCTAssertFalse(saved.contains(fragment))
        }
    }

    func testIdentityChallengeNeverSavedForReplay() throws {
        let (router, backend) = try fixture(.guest)
        XCTAssertEqual(router.open(RouteRequest(route: "Reverify", values: input, from: .inApp)).kind, .requireLogin)
        XCTAssertNil(backend.read())
    }

    func testExternalEntryCannotStartVerificationOrDownload() throws {
        let (router, _) = try fixture()
        let deepLink = RouteRequest(route: "DataCopy", values: input, from: .deeplink)
        XCTAssertEqual(router.open(deepLink).kind, .reject)
        for source in [RouteSource.deeplink, .bridge, .pendingAction, .agentCard] {
            let request = RouteRequest(route: "Reverify", values: [:], from: source)
            XCTAssertEqual(router.open(request).kind, .reject)
        }
        let push = RouteRequest(route: "Reverify", values: input, from: .push)
        XCTAssertEqual(router.open(push).route, "Messages")
        XCTAssertFalse(router.path.contains { $0.route == "Reverify" || $0.route == "DataCopy" })
    }
}
