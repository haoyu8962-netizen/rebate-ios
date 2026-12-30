@testable import Couli
import Router
import XCTest

final class LoginPresentationTests: XCTestCase {
    private let origin = RouteDestination(route: "ProductDetail")
    private let first = RouteDestination(route: RoutePolicy.login, fromForceUpdatePage: true)
    private let agreement = RouteDestination(route: "Agreement", readonly: true)

    func testModalSeparatesOriginAndOnlyPopsItsOwnPages() {
        let path = [origin, first, agreement]
        let state = LoginPresentation(path)
        XCTAssertEqual(state.base, [origin])
        XCTAssertEqual(state.login, first)
        XCTAssertEqual(state.pages, [agreement])
        XCTAssertEqual(state.returning(to: [], current: path), [origin, first])
        XCTAssertNil(state.returning(to: [origin.id], current: path))
        XCTAssertNil(state.returning(to: [agreement.id], current: path), "没有退栈就不写路由")
    }

    func testLatePopCannotOverwriteAnotherLoginOrSuccessfulResume() {
        let state = LoginPresentation([origin, first, agreement])
        XCTAssertNil(state.returning(to: [], current: [origin]))
        let next = RouteDestination(route: RoutePolicy.login)
        XCTAssertNil(state.returning(to: [], current: [origin, next, agreement]))
        XCTAssertNil(state.returning(to: [], current: [origin, first, agreement, next]))
        XCTAssertNil(LoginPresentation([origin]).login)
        XCTAssertEqual(LoginPresentation([origin]).base, [origin])
    }
}
