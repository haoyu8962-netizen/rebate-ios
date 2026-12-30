import Generated
import XCTest
@testable import Router

@MainActor
final class RouterEntryReportingTests: XCTestCase {
    private var state = GuardState(
        privacyState: .consented, updateState: .ok, sessionState: .loggedIn,
        environmentSettled: true, appVersion: "1.0.0", isDebugBuild: false
    )
    private var events: [String] = []

    private func makeRouter() -> Router {
        let store = PendingActionStore(backend: MemoryPendingBackend())
        let router = Router(pendingStore: store, state: { [unowned self] in state })
        router.onEntryBlocked = { [unowned self] route, entry in
            events.append(route + "/" + entry.rawValue)
        }
        return router
    }

    func testOnlyEntryRestrictionsReport() {
        let router = makeRouter()
        let raw = ["order_id": JSONValue.string("do-not-record")]
        router.open(RouteRequest(route: "Wallet", values: raw, from: .deeplink))
        router.open(RouteRequest(route: "Wallet", values: raw, from: .agentCard))
        router.open(RouteRequest(route: "Login", from: .agentCard))
        XCTAssertEqual(events, ["Wallet/deeplink", "Wallet/in_app", "Login/in_app"])
        XCTAssertTrue(router.path.isEmpty)
        router.open(RouteRequest(route: "OrderDetail", from: .inApp))
        router.open(RouteRequest(route: "Wallet?do-not-record", from: .deeplink))
        router.open(RouteRequest(route: "Wallet", from: .agentCard))
        XCTAssertEqual(events.count, 3)
    }

    func testPushReportsOriginalTargetOnceEvenWhenLoginComesFirst() {
        let router = makeRouter()
        state.session = .guest
        let decision = router.open(RouteRequest(route: "Login", from: .push))
        XCTAssertEqual(decision.kind, .requireLogin)
        XCTAssertEqual(events, ["Login/push"])
        state.session = .loggedIn
        router.open(RouteRequest(route: "Messages", from: .pendingAction))
        XCTAssertEqual(events, ["Login/push"])
    }

    func testPushExecutionDiscardsStaleResponseAndRedactsFallback() {
        let router = makeRouter()
        let request = RouteRequest(route: "Login", values: ["id": .string("do-not-record")], from: .push)
        let result = PushLanding.resolve(lookedUp: request, state: state)
        router.applyPush(result, issuedAt: router.currentGeneration + 1)
        XCTAssertTrue(events.isEmpty)
        router.applyPush(result, issuedAt: router.currentGeneration)
        XCTAssertEqual(events, ["Login/push"])
        XCTAssertEqual(router.path.last?.route, "Messages")
        XCTAssertEqual(router.path.last?.params, [:])
    }

    func testRestoredGuidesRecheckCurrentRulesBeforeOpeningAnything() {
        let store = PendingActionStore(backend: MemoryPendingBackend(), clock: { 0 })
        let router = Router(pendingStore: store, state: { [unowned self] in state })
        router.onEntryBlocked = { [unowned self] route, entry in
            events.append(route + "/" + entry.rawValue)
        }
        let obsolete: [[String: JSONValue]] = [
            ["route": .string("Settings")],
            ["route": .string("WithdrawRecords"), "params": .object(["withdrawal_id": .string("old")])],
        ]
        for values in obsolete {
            XCTAssertTrue(store.save(action: Router.openRouteAction, values: values, now: 0, origin: "agent_card"))
            router.prerequisiteCompleted()
            router.resumePending()
            XCTAssertNil(store.load(now: 0))
            XCTAssertTrue(router.path.isEmpty)
        }
        XCTAssertEqual(events, ["Settings/in_app", "WithdrawRecords/in_app"])
        state.session = .guest
        router.open(RouteRequest(route: "Wallet", from: .agentCard))
        state.session = .loggedIn
        router.prerequisiteCompleted()
        router.resumePending()
        XCTAssertEqual(router.path.map(\.route).filter { $0 == "Wallet" }.count, 1)
        XCTAssertNil(store.load(now: 0))
        XCTAssertEqual(events.count, 2)
    }

    func testPrivacyAndUpdateChecksAreNotBlockedEntries() {
        let router = makeRouter()
        state.privacy = .basicMode
        router.open(RouteRequest(route: "Wallet", from: .deeplink))
        state.privacy = .consented
        state.update = .checking
        router.open(RouteRequest(route: "Login", from: .push))
        state.update = .unknown
        let fallback = router.open(RouteRequest(route: "AuthManage", from: .push))
        XCTAssertEqual(fallback.route, "Messages")
        XCTAssertTrue(events.isEmpty)
    }
}
