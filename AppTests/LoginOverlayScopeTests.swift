@testable import Couli
import DesignSystem
import Login
import MeCore
import Router
import SwiftUI
import XCTest

/// 根界面和登录模态各挂一份客服半屏与轻提示。同一时刻只有当前宿主能读写；
/// 退场宿主、旧请求的绑定晚到写 nil 时，不能清掉别的宿主或新请求的内容。
@MainActor
final class LoginOverlayScopeTests: MeTestCase {
    /// 同一组归属规则分别用在客服半屏和登录提示上。
    private struct Surface<Item: Equatable> {
        let present: @MainActor () throws -> Item
        let current: @MainActor () -> Item?
        let binding: @MainActor (LoginOverlayScope) -> Binding<Item?>
    }

    override func setUpWithError() throws {
        try super.setUpWithError()
        UserDefaultsPendingBackend().delete()
    }

    override func tearDown() {
        UserDefaultsPendingBackend().delete()
        super.tearDown()
    }

    private func serviceSurface(_ fixture: MeAppFixture) -> Surface<CsSheet> {
        let entry: CustomerServiceEntry = fixture.me.cs
        return Surface(
            present: {
                entry.open(from: RoutePolicy.login)
                return try XCTUnwrap(entry.sheet)
            },
            current: { entry.sheet },
            binding: { $0.customerService(entry) }
        )
    }

    private func noticeSurface(_ fixture: MeAppFixture) -> Surface<CouliToastMessage> {
        let login = fixture.login
        return Surface(
            present: {
                // 文字相同也是两次请求，只能靠 id 区分。
                let message = CouliToastMessage("notice")
                login.toast = message
                return message
            },
            current: { login.toast },
            binding: { $0.notice(login) }
        )
    }

    private func root(_ router: Router) -> LoginOverlayScope {
        LoginOverlayScope(router: router, loginID: nil)
    }

    private func openLogin(_ router: Router) throws -> LoginOverlayScope {
        router.open(RouteRequest(route: RoutePolicy.login, from: .inApp))
        let page = try XCTUnwrap(router.path.last)
        XCTAssertEqual(page.route, RoutePolicy.login)
        return LoginOverlayScope(router: router, loginID: page.id)
    }

    // MARK: - 宿主归属

    func testRootAndLoginOwnershipFollowsLivePath() throws {
        let fixture = make(account: nil)
        // Router 的 state 以 unowned 引用 AppRouting，测试期间保持与 App 一致的宿主生命期。
        defer { withExtendedLifetime(fixture) {} }
        let router = fixture.router
        let root = root(router)
        XCTAssertTrue(root.active)
        router.open(RouteRequest(route: "Settings", from: .inApp))
        XCTAssertTrue(root.active, "普通页面仍由根宿主显示")

        let first = try openLogin(router)
        XCTAssertEqual([root.active, first.active], [false, true])
        router.open(RouteRequest(route: "Help", from: .inApp))
        XCTAssertEqual(router.path.last?.route, "Help")
        XCTAssertEqual([root.active, first.active], [false, true], "关联页面仍在登录模态里")

        router.path.removeAll { $0.route != "Settings" }
        XCTAssertEqual([root.active, first.active], [true, false], "退场后马上交还根宿主")

        let second = try openLogin(router)
        XCTAssertNotEqual(first.loginID, second.loginID)
        XCTAssertEqual([root.active, first.active, second.active], [false, false, true])
    }

    func testRestrictedLoginReplacementTransfersOwnership() throws {
        let fixture = make(account: nil)
        let router = fixture.router
        let root = root(router)
        let ordinary = try openLogin(router)
        fixture.routing.on10405(minSupported: "99.0.0")
        XCTAssertEqual([root.active, ordinary.active], [true, false], "强更页由根宿主显示")

        router.openFromForceUpdatePage(RouteRequest(route: RoutePolicy.login, from: .inApp))
        let restricted = try LoginOverlayScope(router: router, loginID: XCTUnwrap(router.path.last).id)
        XCTAssertEqual([root.active, ordinary.active, restricted.active], [false, false, true])
    }

    // MARK: - 会话失效提示

    private func checkExpiryNotice(below document: RouteRequest) throws {
        let fixture = make(account: nil)
        let router = fixture.router
        let root = root(router)
        let host = try openLogin(router)
        _ = fixture.login.pageConfig(restricted: false, loginID: host.loginID)
        router.open(document)
        XCTAssertEqual(router.path.last?.route, document.route)

        fixture.login.openSessionExpiredLogin()

        XCTAssertEqual(router.path.map(\.id), [host.loginID])
        XCTAssertTrue(host.active, "原登录宿主继续有效")
        XCTAssertEqual(
            host.notice(fixture.login).wrappedValue?.text,
            LoginDraftTexts.text(LoginKeys.sessionExpired)
        )
        XCTAssertNil(root.notice(fixture.login).wrappedValue, "被盖住的根宿主不能同时显示和播报")

        host.notice(fixture.login).wrappedValue = nil
        XCTAssertNil(fixture.login.toast)
        router.removeRoute(RoutePolicy.login)
        XCTAssertNil(root.notice(fixture.login).wrappedValue, "已消费的提示不在根宿主重放")
    }

    func testExpiryBelowHelpIsVisibleOnlyInReusedLogin() throws {
        try checkExpiryNotice(below: RouteRequest(route: "Help", from: .inApp))
    }

    func testExpiryBelowAgreementIsVisibleOnlyInReusedLogin() throws {
        try checkExpiryNotice(
            below: RouteRequest(route: "Agreement", values: ["type": .string("privacy")], from: .inApp)
        )
    }

    // MARK: - 迟到写回

    /// 根 → 登录 A → 根 → 登录 B：每次移交后，前一个宿主的绑定都读不到、也清不掉同一条内容。
    private func checkHandoffs(_ surface: Surface<some Equatable>, router: Router) throws {
        let root = root(router)
        let item = try surface.present()
        let rootBinding = surface.binding(root)
        XCTAssertEqual(rootBinding.wrappedValue, item)

        let first = try openLogin(router)
        XCTAssertNil(rootBinding.wrappedValue, "根宿主让出后，原绑定也要停止显示")
        rootBinding.wrappedValue = nil
        XCTAssertEqual(surface.current(), item, "根宿主让出后的 nil 不能清掉登录宿主的内容")
        let firstBinding = surface.binding(first)
        XCTAssertEqual(firstBinding.wrappedValue, item)

        router.presentedLogin.wrappedValue = nil
        XCTAssertTrue(router.path.isEmpty)
        XCTAssertNil(firstBinding.wrappedValue)
        firstBinding.wrappedValue = nil
        XCTAssertEqual(surface.current(), item, "登录退场后的 nil 不能清掉根宿主的内容")
        XCTAssertEqual(surface.binding(root).wrappedValue, item)

        let second = try openLogin(router)
        XCTAssertNotEqual(first.loginID, second.loginID)
        XCTAssertNil(firstBinding.wrappedValue)
        firstBinding.wrappedValue = nil
        XCTAssertEqual(surface.current(), item, "登录 A 的 nil 不能清掉登录 B 的内容")

        let secondBinding = surface.binding(second)
        XCTAssertEqual(secondBinding.wrappedValue, item)
        secondBinding.wrappedValue = nil
        XCTAssertNil(surface.current(), "当前宿主仍能正常关闭")
    }

    func testServiceSheetSurvivesLateNilAcrossHosts() throws {
        let fixture = make(account: nil)
        try checkHandoffs(serviceSurface(fixture), router: fixture.router)
    }

    func testNoticeSurvivesLateNilAcrossHosts() throws {
        let fixture = make(account: nil)
        try checkHandoffs(noticeSurface(fixture), router: fixture.router)
    }

    /// 宿主没变、内容已换：只看宿主是否当前不够，还要核对请求编号。
    private func checkReplacement(_ surface: Surface<some Equatable>, in scope: LoginOverlayScope) throws {
        let old = try surface.present()
        let oldBinding = surface.binding(scope)
        XCTAssertEqual(oldBinding.wrappedValue, old)
        let new = try surface.present()
        XCTAssertNotEqual(old, new)

        oldBinding.wrappedValue = nil
        XCTAssertEqual(surface.current(), new, "旧请求的 nil 不能清掉新请求")

        let newBinding = surface.binding(scope)
        XCTAssertEqual(newBinding.wrappedValue, new)
        newBinding.wrappedValue = nil
        XCTAssertNil(surface.current())
    }

    func testServiceSheetReplacementRejectsOldNil() throws {
        let fixture = make(account: nil)
        try checkReplacement(serviceSurface(fixture), in: root(fixture.router))
        try checkReplacement(serviceSurface(fixture), in: openLogin(fixture.router))
    }

    func testNoticeReplacementRejectsOldNil() throws {
        let fixture = make(account: nil)
        try checkReplacement(noticeSurface(fixture), in: root(fixture.router))
        try checkReplacement(noticeSurface(fixture), in: openLogin(fixture.router))
    }

    /// 根宿主让出又收回后重新变为当前，它在让出前拿到的绑定仍只认当时那条请求。
    private func checkReturnedRoot(_ surface: Surface<some Equatable>, router: Router) throws {
        let root = root(router)
        let old = try surface.present()
        let oldBinding = surface.binding(root)
        XCTAssertEqual(oldBinding.wrappedValue, old)
        _ = try openLogin(router)
        let new = try surface.present()
        router.presentedLogin.wrappedValue = nil
        XCTAssertTrue(root.active)

        oldBinding.wrappedValue = nil
        XCTAssertEqual(surface.current(), new, "宿主重新有效不等于旧请求重新有效")
        XCTAssertEqual(surface.binding(root).wrappedValue, new)
    }

    func testReturnedRootCannotClearNewServiceSheet() throws {
        let fixture = make(account: nil)
        try checkReturnedRoot(serviceSurface(fixture), router: fixture.router)
    }

    func testReturnedRootCannotClearNewNotice() throws {
        let fixture = make(account: nil)
        try checkReturnedRoot(noticeSurface(fixture), router: fixture.router)
    }

    func testInactiveHostCannotWriteNotice() throws {
        let fixture = make(account: nil)
        let root = root(fixture.router)
        let host = try openLogin(fixture.router)
        let current = CouliToastMessage("current")
        fixture.login.toast = current

        root.notice(fixture.login).wrappedValue = CouliToastMessage("late")

        XCTAssertEqual(fixture.login.toast, current)
        XCTAssertEqual(host.notice(fixture.login).wrappedValue, current)
    }
}
