import AuthenticationServices
@testable import Couli
import DesignSystem
@testable import Login
import SnapshotTesting
import SwiftUI
import UIKit
import XCTest

/// APP-17-ios-apple：登录页【通过 Apple 登录】用系统官方按钮。真实 App 组合（MeAppFixture + 本地假服务）里的生产 `LoginView`，
/// 授权换成可控的假适配器（Release 目前不显示这个按钮，见 AppleSignInSwitch；这里只验证按钮本身）。
@MainActor
final class LoginAppleButtonTests: MeTestCase {
    /// 页面外观：可在同一个页面上切换。
    @MainActor
    private final class Appearance: ObservableObject {
        @Published var dark = false
    }

    private struct Themed: View {
        @ObservedObject var appearance: Appearance
        let page: AnyView

        var body: some View {
            page.environment(\.colorScheme, appearance.dark ? .dark : .light)
        }
    }

    private struct Look {
        let fill: ProductVisualPixels.RGB
        let black: Int
        let white: Int
        /// 按钮左右各 6pt（避开圆角的上下段）里不是底色的像素数：应为 0，否则图形或文字顶到边了。
        let clipped: Int
    }

    private static let id = "login.apple"
    private static let attempts = "/v1/auth/oauth-attempts"
    private let appearance = Appearance()
    private let apple = AppFakeAuthorizer(OAuthProvider.apple)
    private var canvas: A11yCanvas?
    /// 页面开着期间一直持有（登录服务对它是弱引用，放掉就不再发请求）。
    private var fixture: MeAppFixture?

    override func setUp() async throws {
        try await super.setUp()
        try A11yTree.enable(self)
        script.ok("POST \(Self.attempts)", "{\"attempt_id\":\"att-1\",\"nonce\":\"nonce-for-test-0001\","
            + "\"expire_at\":\"2099-01-01T00:10:00+08:00\"}")
    }

    override func tearDown() {
        apple.complete(.cancelled)
        canvas?.close()
        canvas = nil
        fixture = nil
        super.tearDown()
    }

    // MARK: - 工具

    private func mount(dark: Bool = false, width: CGFloat = 390, height: CGFloat = 844,
                       size: DynamicTypeSize = .large) async -> A11yCanvas {
        canvas?.close()
        let fixture = make(account: nil)
        self.fixture = fixture
        fixture.login.oauth.authorizers = [OAuthProvider.apple: apple]
        let page = AnyView(LoginView(config: fixture.login.pageConfig(restricted: false)))
        let canvas = A11yCanvas(AnyView(Themed(appearance: appearance, page: page)), width: width, height: height,
                                size: size)
        self.canvas = canvas
        await turn(dark: dark, canvas)
        await canvas.pump(0.8)
        return canvas
    }

    private func turn(dark: Bool, _ canvas: A11yCanvas) async {
        appearance.dark = dark
        canvas.window.overrideUserInterfaceStyle = dark ? .dark : .light
        await canvas.pump()
    }

    private func buttons(_ canvas: A11yCanvas) -> [ASAuthorizationAppleIDButton] {
        func walk(_ view: UIView) -> [ASAuthorizationAppleIDButton] {
            ((view as? ASAuthorizationAppleIDButton).map { [$0] } ?? []) + view.subviews.flatMap(walk)
        }
        return walk(canvas.window)
    }

    private func onlyButton(_ canvas: A11yCanvas, file: StaticString = #filePath,
                            line: UInt = #line) throws -> ASAuthorizationAppleIDButton {
        let found = buttons(canvas)
        XCTAssertEqual(found.count, 1, "登录页应恰好有一个系统官方按钮", file: file, line: line)
        return try XCTUnwrap(found.first, file: file, line: line)
    }

    private func frame(_ view: UIView, _ canvas: A11yCanvas) -> CGRect {
        view.convert(view.bounds, to: canvas.window)
    }

    private func element(_ id: String, _ canvas: A11yCanvas, file: StaticString = #filePath,
                         line: UInt = #line) throws -> A11yNode {
        try XCTUnwrap(A11yTree.elements(canvas.window).first { $0.id == id }, "树里没有 \(id)", file: file, line: line)
    }

    private func toggleAgreement(_ canvas: A11yCanvas) async throws {
        XCTAssertTrue(try A11yTree.activate(element("login.agreeCheckbox", canvas)))
        await canvas.pump()
    }

    /// 按钮底色（左侧八分之一处偏上，避开图形文字）与整个按钮里纯黑、纯白像素数。
    private func look(_ canvas: A11yCanvas) throws -> Look {
        let rect = try frame(onlyButton(canvas), canvas)
        let shot = ProductVisualPixels(ProductVisualRender.image(canvas.window))
        let black = ProductVisualPixels.RGB(red: 0, green: 0, blue: 0)
        let white = ProductVisualPixels.RGB(red: 255, green: 255, blue: 255)
        let fill = shot.color(at: CGPoint(x: rect.minX + rect.width / 8, y: rect.minY + 4))
        let middle = rect.insetBy(dx: 1, dy: CouliRadius.button)
        let sides = [middle.minX, middle.maxX - 6].map { left in
            shot.count(in: CGRect(x: left, y: middle.minY, width: 6, height: middle.height)) {
                !$0.near(fill, tolerance: 8)
            }
        }
        return Look(fill: fill, black: shot.count(in: rect) { $0.near(black, tolerance: 8) },
                    white: shot.count(in: rect) { $0.near(white, tolerance: 8) }, clipped: sides.reduce(0, +))
    }

    /// 【获取验证码】画出来的边界：读屏框外扩了焦点环，不能直接拿来比，按主色底的像素量。
    private func primaryBounds(_ canvas: A11yCanvas) throws -> CGRect {
        let area = try element("login.getCode", canvas).frame
        let shot = ProductVisualPixels(ProductVisualRender.image(canvas.window))
        let fill = ProductVisualPixels.RGB(CouliColor.token("button.primary.default.background"), dark: false)
        func edges(_ length: CGFloat, _ point: (CGFloat) -> CGPoint) throws -> (CGFloat, CGFloat) {
            let hits = (0..<Int(length * shot.scale)).map { (CGFloat($0) + 0.5) / shot.scale }
                .filter { shot.color(at: point($0)).near(fill, tolerance: 6) }
            return try (XCTUnwrap(hits.first), XCTUnwrap(hits.last))
        }
        // 横向取中线（两端是底色）、纵向取左侧一列（避开文字）
        let (left, right) = try edges(area.width) { CGPoint(x: area.minX + $0, y: area.midY) }
        let (top, bottom) = try edges(area.height) { CGPoint(x: area.minX + area.width / 8, y: area.minY + $0) }
        return CGRect(x: area.minX + left, y: area.minY + top, width: right - left, height: bottom - top)
    }

    private func assertStyle(dark: Bool, _ canvas: A11yCanvas, file: StaticString = #filePath,
                             line: UInt = #line) throws {
        let seen = try look(canvas)
        let level = dark ? 255 : 0
        let name = dark ? "深色应为白底黑字" : "浅色应为黑底白字"
        XCTAssertTrue(seen.fill.near(.init(red: level, green: level, blue: level), tolerance: 8),
                      "\(name)，实际底色 \(seen.fill)", file: file, line: line)
        let (background, glyphs) = dark ? (seen.white, seen.black) : (seen.black, seen.white)
        XCTAssertGreaterThan(glyphs, 200, "\(name)：图形和文字没有画出来", file: file, line: line)
        XCTAssertGreaterThan(background, glyphs, name, file: file, line: line)
        XCTAssertEqual(seen.clipped, 0, "\(name)：文字顶到按钮左右边，可能被裁切", file: file, line: line)
    }

    // MARK: - 外观

    func testLightIsBlackAndDarkIsWhite() async throws {
        for dark in [false, true] {
            let canvas = await mount(dark: dark)
            try assertStyle(dark: dark, canvas)
        }
    }

    /// 页面开着时系统外观变了：换成对应样式，仍能点。
    func testStyleFollowsAppearanceChange() async throws {
        let canvas = await mount()
        try await toggleAgreement(canvas)
        for dark in [true, false, true] {
            await turn(dark: dark, canvas)
            try assertStyle(dark: dark, canvas)
        }
        try onlyButton(canvas).sendActions(for: .touchUpInside)
        await waitUntil("切换外观后点按钮没有拉起授权") { self.apple.authorizing }
    }

    /// 与【获取验证码】左右对齐、同高：大字号、窄屏、超过系统按钮自带 375 宽上限的大屏都一样。
    func testSameSizeAsPrimaryButton() async throws {
        for (width, size) in [(CGFloat(390), DynamicTypeSize.large), (320, .large), (440, .large),
                              (390, .accessibility3), (320, .accessibility3), (440, .accessibility5)] {
            let canvas = await mount(width: width, height: 1600, size: size)
            let button = try frame(onlyButton(canvas), canvas)
            let primary = try primaryBounds(canvas)
            let name = "宽 \(width)、字号 \(size)"
            XCTAssertEqual(button.minX, primary.minX, accuracy: 1, "\(name)：左边")
            XCTAssertEqual(button.width, primary.width, accuracy: 1, "\(name)：宽")
            XCTAssertEqual(button.height, primary.height, accuracy: 1, "\(name)：高")
            try assertStyle(dark: false, canvas)
        }
    }

    /// 最窄屏加最大字号：主按钮的字会折成两行，这里保持单行高（不低于命中区），通栏、文字不裁切。
    func testNarrowestScreenWithLargestText() async throws {
        let canvas = await mount(width: 320, height: 2000, size: .accessibility5)
        let button = try frame(onlyButton(canvas), canvas)
        let primary = try primaryBounds(canvas)
        XCTAssertEqual(button.minX, primary.minX, accuracy: 1)
        XCTAssertEqual(button.width, primary.width, accuracy: 1)
        XCTAssertGreaterThanOrEqual(button.height, CouliComponentMetric.buttonMinHeight)
        XCTAssertLessThanOrEqual(button.height, primary.height + 1)
        try assertStyle(dark: false, canvas)
    }

    // MARK: - 行为

    /// 没勾协议：先弹确认框，不向服务端要 nonce、不拉起授权；同意后才发起。
    func testAsksForAgreementBeforeAuthorizing() async throws {
        let canvas = await mount()
        try onlyButton(canvas).sendActions(for: .touchUpInside)
        let asked = await canvas.wait { $0.contains { $0.id == "login.confirm.agreement" } }
        XCTAssertTrue(asked, "没有弹协议确认框")
        XCTAssertTrue(requests("POST", Self.attempts).isEmpty, "没同意协议就发了请求")
        XCTAssertFalse(apple.authorizing)

        let confirm = try XCTUnwrap(A11yTree.elements(canvas.window).first { $0.isButton && $0.label == "同意并登录" },
                                    "确认框没有【同意并登录】")
        XCTAssertTrue(A11yTree.activate(confirm))
        await waitUntil("同意后没有拉起授权") { self.apple.authorizing }
        XCTAssertEqual(requests("POST", Self.attempts).count, 1)
    }

    /// 读屏：只有一个停留点，名字是系统给的，双击与点按同样先问协议。
    func testVoiceOverElementAndActivation() async throws {
        let canvas = await mount()
        let stops = A11yTree.stops(canvas.window).filter { $0.accessibilityLabel?.contains("Apple") == true }
        XCTAssertEqual(stops.count, 1, "读屏应只停一次：\(stops)")
        let node = try element(Self.id, canvas)
        XCTAssertEqual(node.label, try onlyButton(canvas).accessibilityLabel)
        XCTAssertTrue(node.isButton)
        XCTAssertFalse(node.traits.contains(.notEnabled))
        XCTAssertTrue(A11yTree.activate(node))
        let asked = await canvas.wait { $0.contains { $0.id == "login.confirm.agreement" } }
        XCTAssertTrue(asked, "双击后没有弹协议确认框")
        XCTAssertFalse(apple.authorizing)
    }

    /// 授权进行中：原位转圈、占位不变、读屏仍是这个按钮但不可用；取消后恢复官方按钮。
    func testLoadingKeepsPlaceAndRestores() async throws {
        let canvas = await mount()
        try await toggleAgreement(canvas)
        let before = try frame(onlyButton(canvas), canvas)
        try onlyButton(canvas).sendActions(for: .touchUpInside)
        await waitUntil("没有拉起授权") { self.apple.authorizing }
        await canvas.pump()
        XCTAssertTrue(buttons(canvas).isEmpty, "进行中不应还能点官方按钮")
        let loading = try element(Self.id, canvas)
        XCTAssertEqual(loading.label, "通过 Apple 登录")
        XCTAssertTrue(loading.isButton)
        XCTAssertTrue(loading.traits.contains(.notEnabled), "进行中应为不可用")
        XCTAssertEqual(loading.frame.minY, before.minY, accuracy: 0.5, "进行中页面跳动")
        XCTAssertEqual(loading.frame.size.height, before.height, accuracy: 0.5, "进行中高度变了")
        let ground = ProductVisualPixels.RGB(CouliColor.backgroundCanvas, dark: false)
        let center = CGRect(x: before.midX - 12, y: before.midY - 12, width: 24, height: 24)
        let drawn = ProductVisualPixels(ProductVisualRender.image(canvas.window))
            .count(in: center) { !$0.near(ground, tolerance: 12) }
        XCTAssertGreaterThan(drawn, 100, "进行中没有画出转圈")

        apple.complete(.cancelled)
        let restored = await canvas.wait { _ in !self.buttons(canvas).isEmpty }
        XCTAssertTrue(restored, "取消后没有恢复官方按钮")
        let after = try onlyButton(canvas)
        XCTAssertTrue(after.isEnabled)
        XCTAssertFalse(try element(Self.id, canvas).traits.contains(.notEnabled), "恢复后读屏仍报不可用")
        XCTAssertEqual(frame(after, canvas), before)
    }

    /// #24 test-change：限流时保留官方纯黑按钮，显示持续的原因文字。触摸和旁白均不能再次发起授权。
    func testRateLimitedIsDisabledAndExplained() async throws {
        script.on("POST \(Self.attempts)", rateLimitWaitReply(retryAfter: 600))
        let canvas = await mount()
        try await toggleAgreement(canvas)
        try onlyButton(canvas).sendActions(for: .touchUpInside)
        let limited = await canvas.wait { _ in self.buttons(canvas).first?.isEnabled == false }
        XCTAssertTrue(limited, "限流后按钮应不可用")
        XCTAssertTrue(try element(Self.id, canvas).traits.contains(.notEnabled), "限流后读屏应报不可用")
        let notice = try element("login.apple.limited", canvas)
        XCTAssertEqual(notice.label, LoginDraftTexts.text(LoginKeys.rateLimited))
        XCTAssertGreaterThan(notice.frame.height, 0)
        // 等待进度视图换回官方按钮，并确认短时提示消失后，限流原因仍跟随相应登录方式。
        await canvas.pump(3.2)
        let limitedShot = XCTAttachment(image: ProductVisualRender.image(canvas.window))
        limitedShot.name = "apple-limited"
        limitedShot.lifetime = .keepAlways
        add(limitedShot)
        XCTAssertEqual(try element("login.apple.limited", canvas).label, notice.label)
        try assertStyle(dark: false, canvas)
        try onlyButton(canvas).sendActions(for: .touchUpInside)
        XCTAssertFalse(try A11yTree.activate(element(Self.id, canvas)))
        await canvas.pump()
        XCTAssertEqual(requests("POST", Self.attempts).count, 1, "限流期间又发了请求")
        XCTAssertFalse(apple.authorizing)
    }

    // MARK: - 截图基准（浅、深两态；录缺图要设 COULI_RECORD_SNAPSHOTS=1，平时只比对）

    /// #24 test-change：APP-17 定稿去掉设置、手动邀请码入口；整句协议、官方按钮的样式和两态分别断言。
    func testLoginPageSnapshots() async throws {
        for dark in [false, true] {
            let canvas = await mount(dark: dark)
            try assertStyle(dark: dark, canvas)
            let image = ProductVisualRender.image(canvas.window)
            let name = dark ? "dark" : "light"
            let problems = WithdrawVisualRenderJudge.problems(image)
            XCTAssertEqual(problems, [], "\(name)：没有画出页面")
            guard problems.isEmpty else { continue }
            let recording = ProcessInfo.processInfo.environment["COULI_RECORD_SNAPSHOTS"] == "1"
            withSnapshotTesting(record: recording ? .missing : .never) {
                assertSnapshot(of: image, as: .image(precision: 0.99, perceptualPrecision: 0.98), named: name)
            }
        }
    }
}

extension LoginAppleButtonTests {
    func testLoginFont200() async throws {
        for (width, dark) in [(CGFloat(320), false), (390, false), (390, true)] {
            let page = await mount(dark: dark, width: width, height: 1630, size: A11yCanvas.font200)
            try assertStyle(dark: dark, page)
            for id in ["login.phone", "login.link.privacy", "login.link.agreement", "login.getCode"] {
                let node = try XCTUnwrap(A11yTree.node(id, in: page.root), id)
                XCTAssertTrue(page.window.bounds.insetBy(dx: -1, dy: -1).contains(node.frame), node.description)
                XCTAssertFalse(node.label.isEmpty)
            }
            let other = try XCTUnwrap(A11yTree.node("login.otherMethods", in: page.root))
            let traits = UITraitCollection(preferredContentSizeCategory: .accessibilityExtraLarge)
            let font = UIFont.preferredFont(forTextStyle: .footnote, compatibleWith: traits)
            XCTAssertLessThan(other.frame.height, font.lineHeight * 2, other.description)
            page.compareFont200("Login-font200-w\(Int(width))-\(dark ? "dark" : "light")")
        }
    }
}
