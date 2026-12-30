@testable import Couli
import DesignSystem
import Login
import Router
import SwiftUI
import UIKit
import XCTest

/// 去掉《隐私政策》之后的半句，其余照生产文案。
private struct WithoutClause: LoginTexts {
    let base: LoginTexts

    func text(_ key: String) -> String {
        let full = base.text(key)
        guard [LoginKeys.agreeText, LoginKeys.confirmBody, LoginKeys.confirmOAuthBody].contains(key),
              let end = full.range(of: base.text(LoginKeys.agreePrivacy), options: .backwards)?.upperBound
        else { return full }
        return String(full[..<end])
    }

    func format(_ key: String, _ vars: [String: String]) -> String {
        base.format(key, vars)
    }
}

/// 一段画面（整屏宽，从 top 到 bottom）的像素。
private struct Strip {
    let width: Int
    let height: Int
    let bytes: [UInt8]

    /// 明显不同的像素数；尺寸不同即整段不同。
    func difference(_ other: Strip) -> Int {
        guard width == other.width, height == other.height else { return max(bytes.count, other.bytes.count) / 4 }
        return stride(from: 0, to: bytes.count, by: 4).reduce(0) { total, start in
            let differs = (start..<start + 3).contains { abs(Int(bytes[$0]) - Int(other.bytes[$0])) > 24 }
            return differs ? total + 1 : total
        }
    }
}

/// 勾选框的读屏名称（R4 原稿）：受限登录只到两份协议，普通登录接着读自动注册说明。
private enum Statement {
    static let restricted = "我已阅读并同意《用户协议》和《隐私政策》"
    static let ordinary = "我已阅读并同意《用户协议》和《隐私政策》，未注册的手机号验证后将自动注册凑狸账号"
}

/// 整页读屏停留处的名称、值、提示里，含 `clause` 的每一段。
@MainActor
private func spokenTexts(containing clause: String, in root: NSObject) -> [String] {
    A11yTree.stops(root)
        .flatMap { [$0.accessibilityLabel, $0.accessibilityValue, $0.accessibilityHint] }
        .compactMap(\.self)
        .filter { $0.contains(clause) }
}

/// BR-ID-01 细则「受限会话」：从强更页进入的登录只登录已有账号、不建号，所以协议行、读屏名称与提示、协议确认框都不能说「自动注册」。
/// BR-ID-04：普通登录必须保留自动注册说明，并写进勾选框的读屏名称：读屏提示可被用户关闭，不能只放在那里。两种场景的《用户协议》《隐私政策》都能打开。
///
/// 真实 Router、AppLogin、LoginRouteView 与登录页，挂进 A11yCanvas；网络是本地假服务，号码是假号码。
/// 协议行里看得见的说明对读屏隐藏（勾选框名称已读过），无障碍树查不到它是否画出，另用截图比对：把文案里的注册半句去掉再画一次，画面不变才说明原来没有画它。
@MainActor
final class LoginRestrictedNoticeTests: LoginRateLimitWaitPageCase {
    private enum Entry: CaseIterable {
        case ordinary, forceUpdate
    }

    private enum Clause {
        static let banned = "自动注册"
        static let row = "未注册的手机号验证后将自动注册凑狸账号"
        static let sms = "未注册的号码将自动注册凑狸账号"
        static let provider = "首次登录将自动注册凑狸账号"
    }

    private static let smsPath = "/v1/auth/sms-codes"
    private static let appleID = "login.apple"
    private static let attempts = "/v1/auth/oauth-attempts"
    private let apple = AppFakeAuthorizer(OAuthProvider.apple)
    /// 用例期间全部持有（页面配置的闭包对它们是弱引用或无主引用）。
    private var fixtures: [MeAppFixture] = []

    override func setUpWithError() throws {
        try super.setUpWithError()
        UserDefaultsPendingBackend().delete()
    }

    override func tearDown() {
        super.tearDown()
        fixtures = []
        UserDefaultsPendingBackend().delete()
    }

    // MARK: - 进入页面

    /// 按真实入口打开登录页：普通入口，或版本过低后从强更页进入。
    private func open(_ entry: Entry, file: StaticString = #filePath,
                      line: UInt = #line) throws -> (MeAppFixture, RouteDestination) {
        let restricted = entry == .forceUpdate
        let checker = StubUpdateChecker(.success(restricted ? UpdateFixtures.force : UpdateFixtures.ok))
        let fixture = make(account: nil, update: checker)
        fixtures.append(fixture)
        fixture.login.oauth.authorizers = [OAuthProvider.apple: apple]
        let request = RouteRequest(route: RoutePolicy.login, from: .inApp)
        if restricted {
            fixture.routing.on10405(minSupported: "99.0.0")
            fixture.router.openFromForceUpdatePage(request)
        } else {
            fixture.router.open(request)
        }
        let page = try XCTUnwrap(fixture.router.path.last, file: file, line: line)
        XCTAssertEqual(page.route, RoutePolicy.login, "前提：打开的是登录页", file: file, line: line)
        XCTAssertEqual(page.fromForceUpdatePage, restricted, "前提：入口来源", file: file, line: line)
        return (fixture, page)
    }

    private func show(_ page: AnyView, file: StaticString = #filePath, line: UInt = #line) async -> A11yCanvas {
        canvas?.close()
        let shown = A11yCanvas(page)
        canvas = shown
        await shown.pump(0.8)
        let ready = await shown.wait { nodes in
            Set(["login.agreeCheckbox", "login.getCode"]).isSubset(of: nodes.filter(\.isElement).map(\.id))
        }
        XCTAssertTrue(ready, "前提：登录页已显示\(scene(shown))", file: file, line: line)
        return shown
    }

    /// 经生产 LoginRouteView 显示，受限与否由路由来源决定。
    private func showRoute(_ entry: Entry) async throws -> A11yCanvas {
        let (fixture, page) = try open(entry)
        return await show(AnyView(LoginRouteView(destination: page)
                .environmentObject(fixture.router)
                .environmentObject(fixture.login)))
    }

    private func waitForConfirmation(in canvas: A11yCanvas, file: StaticString = #filePath,
                                     line: UInt = #line) async {
        let ready = await canvas.wait { nodes in
            Set(["login.confirm.agreement", "login.confirm.privacy"])
                .isSubset(of: nodes.filter(\.isElement).map(\.id))
        }
        XCTAssertTrue(ready, "协议确认框要有两份协议\(scene(canvas))", file: file, line: line)
    }

    // MARK: - 断言

    private func spoken(_ node: A11yNode) -> [String] {
        [node.label, node.value, node.object.accessibilityHint ?? ""]
    }

    private func assertNoRegistrationClaim(in canvas: A11yCanvas, _ moment: String, file: StaticString = #filePath,
                                           line: UInt = #line) {
        let claims = A11yTree.nodes(canvas.root).filter { node in
            spoken(node).contains { $0.contains(Clause.banned) }
        }
        XCTAssertTrue(claims.isEmpty, "\(moment)：受限登录不建号，不能说自动注册：\(claims)", file: file, line: line)
    }

    private func assertSpoken(_ clause: String, in canvas: A11yCanvas, _ moment: String,
                              file: StaticString = #filePath, line: UInt = #line) {
        let found = A11yTree.elements(canvas.root).contains { $0.label.contains(clause) }
        XCTAssertTrue(found, "\(moment)：普通登录要保留「\(clause)」\(scene(canvas))", file: file, line: line)
    }

    /// 协议是独立的读屏链接，名称是协议名，命中区不小于 44（SwiftUI 读屏框每边外扩 4）。
    private func assertLink(_ id: String, title: String, in canvas: A11yCanvas, file: StaticString = #filePath,
                            line: UInt = #line) throws {
        let link = try XCTUnwrap(node(id, in: canvas), "没有 \(id)\(scene(canvas))", file: file, line: line)
        XCTAssertEqual(link.label, title, file: file, line: line)
        XCTAssertTrue(link.traits.contains(.link), "\(id) 读屏应为链接", file: file, line: line)
        let hit = link.frame.insetBy(dx: 4, dy: 4)
        XCTAssertGreaterThanOrEqual(hit.width, 43.5, "\(id) 命中区宽", file: file, line: line)
        XCTAssertGreaterThanOrEqual(hit.height, 43.5, "\(id) 命中区高", file: file, line: line)
    }

    private func assertNothingSent(file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertTrue(requests("POST", Self.smsPath).isEmpty, "没有同意就发了码", file: file, line: line)
        XCTAssertTrue(requests("POST", Self.attempts).isEmpty, "没有同意就发起了第三方登录", file: file, line: line)
        XCTAssertFalse(apple.authorizing, file: file, line: line)
    }

    // MARK: - 协议行的读屏名称

    func testRestrictedAgreementRowDoesNotAnnounceRegistration() async throws {
        let canvas = try await showRoute(.forceUpdate)
        let title = try XCTUnwrap(node("login.title", in: canvas))
        XCTAssertFalse(title.label.contains("注册"), "旧版本只允许登录已有账号")
        XCTAssertFalse(A11yTree.nodes(canvas.root).contains { $0.label.contains("领券下单") })
        let row = try XCTUnwrap(node("login.agreeCheckbox", in: canvas))
        XCTAssertEqual(row.label, Statement.restricted)
        XCTAssertEqual(row.object.accessibilityHint ?? "", "", "名称已读全，不需要提示")
        XCTAssertFalse(row.traits.contains(.selected), "协议仍默认不勾")
        assertNoRegistrationClaim(in: canvas, "协议行")
    }

    func testOrdinaryAgreementRowSpeaksRegistrationNoticeOnceInLabel() async throws {
        let canvas = try await showRoute(.ordinary)
        XCTAssertTrue(try XCTUnwrap(node("login.title", in: canvas)).label.contains("注册"))
        let row = try XCTUnwrap(node("login.agreeCheckbox", in: canvas))
        XCTAssertEqual(row.label, Statement.ordinary, "关掉读屏提示也要读到自动注册说明")
        XCTAssertEqual(row.object.accessibilityHint ?? "", "", "名称已读全，不再用提示重复")
        XCTAssertEqual(spokenTexts(containing: Clause.row, in: canvas.root), [Statement.ordinary],
                       "整页只在勾选框名称里读一次自动注册说明")
    }

    func testNoAccountIsNotASuccessNotice() throws {
        let (fixture, page) = try open(.forceUpdate)
        let config = fixture.login.pageConfig(restricted: true, loginID: page.id)
        config.onForceUpdate("error.10405.no_account")
        let notice = try XCTUnwrap(fixture.login.toast)
        XCTAssertNotEqual(notice.icon, .success)
        XCTAssertEqual(notice.text, LoginDraftTexts.text("error.10405.no_account"))
    }

    // MARK: - 协议确认框

    func testRestrictedConfirmationsDoNotAnnounceRegistration() async throws {
        var canvas = try await showRoute(.forceUpdate)
        try await type(Self.phoneA, in: canvas)
        try await tap("login.getCode", in: canvas)
        await waitForConfirmation(in: canvas)
        assertNoRegistrationClaim(in: canvas, "获取验证码的确认框")

        canvas = try await showRoute(.forceUpdate)
        try await tap(Self.appleID, in: canvas)
        await waitForConfirmation(in: canvas)
        assertNoRegistrationClaim(in: canvas, "第三方登录的确认框")
        assertNothingSent()
    }

    func testOrdinaryConfirmationsKeepRegistrationNotice() async throws {
        var canvas = try await showRoute(.ordinary)
        try await type(Self.phoneA, in: canvas)
        try await tap("login.getCode", in: canvas)
        await waitForConfirmation(in: canvas)
        assertSpoken(Clause.sms, in: canvas, "获取验证码的确认框")

        canvas = try await showRoute(.ordinary)
        try await tap(Self.appleID, in: canvas)
        await waitForConfirmation(in: canvas)
        assertSpoken(Clause.provider, in: canvas, "第三方登录的确认框")
        assertNothingSent()
    }

    // MARK: - 看得见的说明

    /// 文案取自生产 pageConfig，`stripped` 时去掉注册半句。返回协议行与确认框两段画面。
    private func drawn(_ entry: Entry, stripped: Bool) async throws -> (row: Strip, dialog: Strip) {
        let (fixture, page) = try open(entry)
        let made = fixture.login.pageConfig(restricted: page.fromForceUpdatePage, loginID: page.id)
        let config = LoginPageConfig(service: made.service,
                                     texts: stripped ? WithoutClause(base: made.texts) : made.texts)
        config.restricted = made.restricted
        let canvas = await show(AnyView(LoginView(config: config)))
        let row = try await strip(from: "login.agreeCheckbox", in: canvas) { $0.id == "login.getCode" }

        try await type(Self.phoneA, in: canvas)
        try await tap("login.getCode", in: canvas)
        await waitForConfirmation(in: canvas)
        let accept = made.texts.text(LoginKeys.confirmOK)
        let dialog = try await strip(from: "login.confirm.agreement", in: canvas) { $0.isButton && $0.label == accept }
        return (row, dialog)
    }

    /// 从 `top` 上沿到 `bottom` 上沿。连续两次画面相同才取，避开弹窗动画。
    private func strip(from top: String, in canvas: A11yCanvas, to bottom: (A11yNode) -> Bool,
                       file: StaticString = #filePath, line: UInt = #line) async throws -> Strip {
        var last: Strip?
        for _ in 0..<15 {
            await canvas.pump(0.2)
            let start = try XCTUnwrap(node(top, in: canvas), "没有 \(top)", file: file, line: line).frame.minY
            let end = try XCTUnwrap(A11yTree.elements(canvas.root).first(where: bottom), "没有下边界按钮",
                                    file: file, line: line).frame.minY
            let next = try pixels(canvas.window, from: start, to: end, file: file, line: line)
            if let last, last.difference(next) == 0 {
                return next
            }
            last = next
        }
        XCTFail("画面一直没有稳定", file: file, line: line)
        return try XCTUnwrap(last, file: file, line: line)
    }

    private func pixels(_ window: UIWindow, from top: CGFloat, to bottom: CGFloat, file: StaticString,
                        line: UInt) throws -> Strip {
        XCTAssertGreaterThan(bottom, top + 20, "前提：上下边界次序", file: file, line: line)
        let image = ProductVisualRender.image(window)
        let area = CGRect(x: 0, y: (top * image.scale).rounded(), width: window.bounds.width * image.scale,
                          height: ((bottom - top) * image.scale).rounded())
        let part = try XCTUnwrap(image.cgImage?.cropping(to: area), "截不到画面", file: file, line: line)
        var bytes = [UInt8](repeating: 0, count: part.width * part.height * 4)
        let copied = bytes.withUnsafeMutableBytes { buffer in
            guard let context = CGContext(data: buffer.baseAddress, width: part.width, height: part.height,
                                          bitsPerComponent: 8, bytesPerRow: part.width * 4,
                                          space: CGColorSpaceCreateDeviceRGB(),
                                          bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
            else { return false }
            context.draw(part, in: CGRect(x: 0, y: 0, width: part.width, height: part.height))
            return true
        }
        XCTAssertTrue(copied, "读不到像素", file: file, line: line)
        XCTAssertGreaterThan(Set(bytes).count, 8, "截到的是空白画面", file: file, line: line)
        return Strip(width: part.width, height: part.height, bytes: bytes)
    }

    /// 同一次运行里先证明去掉半句后画面确实会变（普通登录），再要求受限登录的画面不变。
    func testRegistrationClauseIsDrawnOnlyForOrdinaryLogin() async throws {
        let ordinary = try await drawn(.ordinary, stripped: false)
        let ordinaryStripped = try await drawn(.ordinary, stripped: true)
        XCTAssertGreaterThan(ordinary.row.difference(ordinaryStripped.row), 500, "普通登录的协议行要画出自动注册说明")
        XCTAssertGreaterThan(ordinary.dialog.difference(ordinaryStripped.dialog), 500, "普通登录的确认框要画出自动注册说明")

        let restricted = try await drawn(.forceUpdate, stripped: false)
        let restrictedStripped = try await drawn(.forceUpdate, stripped: true)
        XCTAssertLessThan(restricted.row.difference(restrictedStripped.row), 50, "受限登录的协议行画出了自动注册说明")
        XCTAssertLessThan(restricted.dialog.difference(restrictedStripped.dialog), 50, "受限登录的确认框画出了自动注册说明")
        assertNothingSent()
    }

    // MARK: - 协议链接

    /// 协议行和确认框里的两份协议都能从当前登录页打开；看协议不勾选、不发码。
    func testBothDocumentsOpenFromRowAndConfirmationInEitherEntry() async throws {
        for entry in Entry.allCases {
            let (fixture, page) = try open(entry)
            let config = fixture.login.pageConfig(restricted: page.fromForceUpdatePage, loginID: page.id)
            let titles = ["agreement": config.texts.text(LoginKeys.agreeAgreement),
                          "privacy": config.texts.text(LoginKeys.agreePrivacy)]
            let canvas = await show(AnyView(LoginView(config: config)))
            let stack = fixture.router.path
            try await type(Self.phoneA, in: canvas)
            for (kind, title) in titles.sorted(by: { $0.key < $1.key }) {
                try assertLink("login.link." + kind, title: title, in: canvas)
                try await tap("login.link." + kind, in: canvas)
                assertOpened(kind, above: stack, in: fixture.router, "\(entry) 协议行")
                fixture.router.path = stack

                try await tap("login.getCode", in: canvas)
                await waitForConfirmation(in: canvas)
                try assertLink("login.confirm." + kind, title: title, in: canvas)
                try await tap("login.confirm." + kind, in: canvas)
                assertOpened(kind, above: stack, in: fixture.router, "\(entry) 确认框")
                fixture.router.path = stack
                let row = await canvas.wait { nodes in
                    nodes.contains { $0.id == "login.agreeCheckbox" && $0.isElement && !$0.traits.contains(.selected) }
                }
                XCTAssertTrue(row, "\(entry)：看协议不等于同意\(scene(canvas))")
            }
            assertNothingSent()
        }
    }

    private func assertOpened(_ kind: String, above stack: [RouteDestination], in router: Router, _ moment: String,
                              file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertEqual(router.path.count, stack.count + 1, "\(moment)：应打开一页协议", file: file, line: line)
        XCTAssertEqual(Array(router.path.dropLast()), stack, "\(moment)：登录页留在下面", file: file, line: line)
        XCTAssertEqual(router.path.last?.route, "Agreement", moment, file: file, line: line)
        XCTAssertEqual(router.path.last?.params, ["type": .string(kind)], moment, file: file, line: line)
        XCTAssertEqual(router.path.last?.fromForceUpdatePage, stack.last?.fromForceUpdatePage,
                       "\(moment)：入口来源要带到协议页", file: file, line: line)
    }
}
