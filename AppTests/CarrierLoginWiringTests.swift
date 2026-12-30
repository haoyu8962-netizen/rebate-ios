@testable import Couli
import CouliNetwork
import Foundation
import Login
import MeCore
import Privacy
import Router
import XCTest

final class CarrierLoginWiringTests: MeTestCase {
    func testCurrentDistributionHasNoCarrierSDKAndDoesNotPrefetch() {
        let guest = make(account: nil)
        guest.router.open(RouteRequest(route: RoutePolicy.login, from: .inApp))
        let config = guest.login.pageConfig(restricted: false)
        XCTAssertNil(config.carrier)
        XCTAssertNil(guest.login.pageConfig(restricted: true).carrier)
        let model = LoginViewModel(config: config)
        model.appeared()
        XCTAssertEqual(model.step, .phone)
        XCTAssertFalse(model.agreed)
        XCTAssertTrue(requests("POST", "/v1/auth/login/one-tap").isEmpty)
        XCTAssertTrue(requests("POST", "/v1/auth/login/sms").isEmpty)
    }

    func testNoFactoryCallWithoutGeneratedOperationOrBeforeConsent() {
        var initializations = 0
        let runtime = CarrierLoginRuntime {
            initializations += 1
            return nil
        }
        XCTAssertNil(runtime.session(route: UUID()) { true })
        XCTAssertEqual(initializations, 0)
        runtime.consented()
        XCTAssertEqual(initializations, ApiClient.supportsCarrierLogin ? 1 : 0)
        runtime.withdraw()
        XCTAssertNil(runtime.session(route: UUID()) { true })
    }

    func testCarrierIsLastInConsentInitialization() {
        XCTAssertEqual(PrivacyInitStep.order, ["device_register", "push", "union", "crash", "wechat", "carrier"])
    }

    func testOnlyTheMethodFromTheCurrentFullAccountIsRemembered() {
        let app = make()
        let generation = app.client.sessionGeneration
        app.login.service.onLoginMethod?(generation &+ 1, "carrier_one_tap")
        app.login.service.onLoginMethod?(generation, "carrier")
        XCTAssertNil(app.local.lastLoginMethod)
        app.login.service.onLoginMethod?(generation, "carrier_one_tap")
        XCTAssertEqual(app.local.lastLoginMethod, .carrier)
        XCTAssertEqual(app.login.pageConfig(restricted: false).previousMethod, "carrier_one_tap")
        XCTAssertNil(app.login.pageConfig(restricted: true).previousMethod)
        app.login.service.onLoginMethod?(generation, "unit-test-credential")
        XCTAssertEqual(app.local.lastLoginMethod, .carrier)
        app.me.privacy.withdraw()
        XCTAssertNil(app.login.pageConfig(restricted: false).previousMethod)
        XCTAssertNil(app.local.lastLoginMethod)
    }
}
