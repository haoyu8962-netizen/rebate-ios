import ClientCore
@testable import Couli
import CouliNetwork
import Foundation
import Generated
import Privacy
import Router
import Session
import XCTest

@MainActor
final class FavoriteConsentTests: XCTestCase {
    private func fixture(readonly: Bool = false) throws -> DetailFavorite {
        let store = MemoryPrivacyStore()
        store.decisionRaw = "basic_mode"
        store.basicMode = true
        let privacy = PrivacyController(store: store, clock: { 1 }, bundledPolicyVersion: "1")
        let destination = RouteDestination(route: "ProductDetail", readonly: readonly)
        var routes = Routes.all
        routes["Favorites"] = try XCTUnwrap(routes["Favorites"]).withSinceIOS("0.0.0")
        let pending = PendingActionStore(backend: MemoryPendingBackend(), clock: { 100 })
        let router = Router(routes: routes, pendingStore: pending, state: {
            GuardState(
                privacyState: privacy.state.decision == .consented ? .consented : .basicMode,
                updateState: .ok, sessionState: .guest, environmentSettled: true,
                appVersion: "1.0.0", isDebugBuild: true
            )
        })
        router.path = [destination]
        let client = ApiClient(
            identity: ClientIdentity(platform: "ios", appVersion: "1.0.0", build: "1", channel: "c"),
            context: {
                NetworkContext(privacy: PrivacyRaw.full, environmentSettled: false, credentialsReadable: true,
                               update: UpdateRaw.supported, apiBaseURL: nil)
            },
            tokens: MemorySessionTokens(),
            pendingKeys: PendingKeyStore(backend: MemoryPendingKeyBackend(), clock: { 0 })
        )
        let target = try XCTUnwrap(FavoriteTarget(platform: "taobao", key: "tb:123"))
        return DetailFavorite(target: target, origin: destination.id, client: client, privacy: privacy,
                              router: router, updates: FavoriteUpdates(), readable: {
                                  XCTAssertEqual(privacy.state.decision, .consented)
                                  return true
                              }, canWrite: {
                                  XCTFail("同意或登录前不应尝试写入")
                                  return false
                              }, notify: { key in XCTFail("不应发起收藏 \(key)") })
    }

    func testDeclineDropsPendingEvenIfConsentIsGivenLater() throws {
        let action = try fixture()
        action.toggle(action.target.fields)
        XCTAssertTrue(action.privacy.state.mustPrompt)
        action.privacy.disagree()
        action.resume()
        XCTAssertNotNil(action.router.pendingAction("favorite_product"))
        action.privacy.stillDisagree()
        action.resume()
        XCTAssertNil(action.router.pendingAction("favorite_product"))
        action.privacy.requestFullFunction()
        action.privacy.agree()
        action.resume()
        XCTAssertEqual(action.router.path.last?.route, "ProductDetail")
        XCTAssertFalse(action.busy)
    }

    func testConsentOpensLoginOnlyOnceAndCancellationDoesNotReplay() throws {
        let action = try fixture()
        action.toggle(action.target.fields)
        action.privacy.agree()
        action.resume()
        action.resume()
        XCTAssertEqual(action.router.path.compactMap(\.route), ["ProductDetail", "Login"])
        action.router.path.removeLast()
        action.resume()
        XCTAssertNil(action.router.pendingAction("favorite_product"))
        XCTAssertFalse(action.busy)
    }

    func testOnlyBasicReadonlyProductCanRequestConsent() {
        let product = RouteDestination(route: "ProductDetail", readonly: true)
        XCTAssertTrue(DetailFavorite.canOffer(on: product, basic: true))
        XCTAssertFalse(DetailFavorite.canOffer(on: product, basic: false))
        let other = RouteDestination(route: "Search", readonly: true)
        XCTAssertFalse(DetailFavorite.canOffer(on: other, basic: true))
    }

    func testBasicReadonlyDetailRetainsIntentOnlyUntilLoginIsCancelled() throws {
        let action = try fixture(readonly: true)
        action.toggle(action.target.fields)
        XCTAssertTrue(action.privacy.state.mustPrompt)
        XCTAssertEqual(action.router.path.compactMap(\.route), ["ProductDetail"])
        XCTAssertNotNil(action.router.pendingAction("favorite_product"))
        action.privacy.agree()
        action.resume()
        action.resume()
        XCTAssertEqual(action.router.path.compactMap(\.route), ["ProductDetail", "Login"])
        action.router.path.removeLast()
        action.resume()
        XCTAssertNil(action.router.pendingAction("favorite_product"))
        XCTAssertFalse(action.busy)
    }

    func testLeavingOldPagePreservesNewerIntent() throws {
        let action = try fixture()
        action.toggle(action.target.fields)
        XCTAssertTrue(action.router.registerAction("other", params: ["key": "in-app"]))
        action.leave()
        XCTAssertEqual(action.router.pendingAction("other")?["key"] as? String, "in-app")
    }
}
