@testable import Couli
import DesignSystem
import Login
import Router
import SwiftUI
import UIKit
import XCTest

/// 第三方登录没成功时，登录页顶部提示要画警告三角，不能画成功勾。取消和成功都不出提示；短信失败、会话过期的图标不受影响。
///
/// 真实 Router、AppLogin.pageConfig、OAuthLoginService 与登录页，挂进 A11yCanvas；网络是本地假服务，授权用假适配器。
/// 图标对读屏没有名字，所以看画面：截下提示左侧，与设计系统用同一句话画出的各种图标比，取最像的一种。
@MainActor
final class LoginOAuthNoticeIconTests: LoginRateLimitWaitPageCase {
    private enum Entry: CaseIterable {
        case ordinary, forceUpdate
    }

    /// 提示左侧（图标所在）的一小块画面。
    private struct Mark {
        let pixels: ProductVisualPixels

        /// 明显不同的像素数；尺寸不同即整块不同。
        func difference(_ other: Mark) -> Int {
            guard pixels.width == other.pixels.width, pixels.height == other.pixels.height else {
                return max(pixels.width * pixels.height, other.pixels.width * other.pixels.height)
            }
            return (0..<pixels.height).reduce(0) { total, row in
                total + (0..<pixels.width).count { column in
                    !pixels.color(px: column, row).near(other.pixels.color(px: column, row), tolerance: 24)
                }
            }
        }
    }

    private static let appleID = "login.apple"
    private static let attempts = "/v1/auth/oauth-attempts"
    private static let appleLogin = "/v1/auth/login/apple"
    private static let credential = OAuthAuthorization.credential(
        .apple(identityToken: "token-for-test", authorizationCode: "code-for-test")
    )
    private let apple = AppFakeAuthorizer(OAuthProvider.apple)
    /// 用例期间全部持有（页面配置的闭包对它们是弱引用或无主引用）。
    private var fixtures: [MeAppFixture] = []

    override func setUpWithError() throws {
        try super.setUpWithError()
        UserDefaultsPendingBackend().delete()
        script.ok("POST \(Self.attempts)", "{\"attempt_id\":\"att-1\",\"nonce\":\"nonce-for-test-0001\","
            + "\"expire_at\":\"2099-01-01T00:10:00+08:00\"}")
    }

    override func tearDown() {
        apple.complete(.cancelled)
        super.tearDown()
        fixtures = []
        UserDefaultsPendingBackend().delete()
    }

    // MARK: - 进入页面

    /// 按真实入口打开登录路由，返回生产页面配置。
    private func open(_ entry: Entry = .ordinary, file: StaticString = #filePath,
                      line: UInt = #line) throws -> (MeAppFixture, LoginPageConfig) {
        let restricted = entry == .forceUpdate
        let fixture = make(account: nil, update: StubUpdateChecker(.success(restricted ? UpdateFixtures.force
                : UpdateFixtures.ok)))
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
        return (fixture, fixture.login.pageConfig(restricted: restricted, loginID: page.id))
    }

    private func show(_ page: some View, settle: Double = 0.8) async -> A11yCanvas {
        canvas?.close()
        let shown = A11yCanvas(AnyView(page))
        canvas = shown
        await shown.pump(settle)
        return shown
    }

    /// 勾协议、点【通过 Apple 登录】。
    private func tapApple(in canvas: A11yCanvas, file: StaticString = #filePath, line: UInt = #line) async throws {
        try await tap("login.agreeCheckbox", in: canvas, file: file, line: line)
        try await tap(Self.appleID, in: canvas, file: file, line: line)
    }

    /// 点按钮并等到授权界面拉起。
    private func startApple(in canvas: A11yCanvas, file: StaticString = #filePath, line: UInt = #line) async throws {
        try await tapApple(in: canvas, file: file, line: line)
        await waitUntil("没有拉起授权", file: file, line: line) { self.apple.authorizing }
    }

    // MARK: - 看图标

    /// 顶部提示（手机号框下可能有同一句话，取最上面的）。
    private func notice(_ message: String, in canvas: A11yCanvas) -> A11yNode? {
        A11yTree.elements(canvas.root).filter { $0.label.contains(message) }.min { $0.frame.minY < $1.frame.minY }
    }

    private func mark(_ notice: A11yNode, in canvas: A11yCanvas) throws -> Mark {
        let image = ProductVisualRender.image(canvas.window)
        let side = CGRect(x: notice.frame.minX, y: notice.frame.minY, width: CouliSpacing.s4 * 3,
                          height: notice.frame.height)
        let area = side.applying(CGAffineTransform(scaleX: image.scale, y: image.scale)).integral
        let part = try XCTUnwrap(image.cgImage?.cropping(to: area), "截不到提示")
        return Mark(pixels: ProductVisualPixels(UIImage(cgImage: part, scale: image.scale, orientation: .up)))
    }

    /// 设计系统在同样宽度、同样位置画出的这句提示。
    private func reference(_ message: String, _ icon: CouliToastIcon) async throws -> Mark {
        let toast = CouliToastMessage(message, icon: icon)
        let page = Color.clear.frame(maxWidth: .infinity, maxHeight: .infinity)
            .couliToast(.constant(toast), duration: 60, reservesSpace: true)
        let canvas = await show(page)
        return try mark(XCTUnwrap(notice(message, in: canvas), "参考提示没有画出来"), in: canvas)
    }

    /// 等提示出现，从出现截到消失（约 2 秒，含进出动画），再判断画的是哪种图标；分不清时失败并返回 nil。
    private func shownIcon(_ message: String, in canvas: A11yCanvas, _ moment: String, file: StaticString = #filePath,
                           line: UInt = #line) async throws -> CouliToastIcon? {
        XCTAssertFalse(message.isEmpty, "前提：\(moment)要有文案", file: file, line: line)
        var marks: [Mark] = []
        let deadline = Date().addingTimeInterval(8)
        while Date() < deadline {
            if let node = notice(message, in: canvas) {
                try marks.append(mark(node, in: canvas))
            } else if !marks.isEmpty {
                break
            }
            await canvas.pump(0.05)
        }
        guard !marks.isEmpty else {
            XCTFail("\(moment)：没有提示「\(message)」\(scene(canvas))", file: file, line: line)
            return nil
        }
        var references: [(icon: CouliToastIcon, mark: Mark)] = []
        for icon in [CouliToastIcon.success, .info, .warning, .copy] {
            try await references.append((icon, reference(message, icon)))
        }
        let ranked = references.map { candidate in
            (icon: candidate.icon, mark: candidate.mark,
             off: marks.map { $0.difference(candidate.mark) }.min() ?? .max)
        }.sorted { $0.off < $1.off }
        let best = ranked[0]
        let gap = ranked.dropFirst().map { $0.mark.difference(best.mark) }.min() ?? 0
        XCTAssertGreaterThan(gap, 100, "前提：各种图标的画面要分得开", file: file, line: line)
        guard best.off * 3 < gap else {
            XCTFail("\(moment)：认不出图标，差异 \(ranked.map { "\($0.icon)=\($0.off)" })", file: file, line: line)
            return nil
        }
        return best.icon
    }

    private func assertWarning(_ key: String, _ config: LoginPageConfig, in canvas: A11yCanvas, _ moment: String,
                               file: StaticString = #filePath, line: UInt = #line) async throws {
        let name = config.texts.text(LoginKeys.providerName(OAuthProvider.apple))
        // 假服务的 trace_id 固定以 6789ab 结尾
        let message = config.texts.format(key, ["provider_name": name, "trace6": "6789ab"])
        let icon = try await shownIcon(message, in: canvas, moment, file: file, line: line)
        XCTAssertEqual(icon, .warning, "\(moment)：没登录成功，提示要画警告", file: file, line: line)
    }

    /// `seconds` 秒内页面没有多出任何读屏文字（按钮自身的转圈与恢复除外）。
    private func assertNothingNew(in canvas: A11yCanvas, since before: Set<String>, _ moment: String,
                                  seconds: Double = 1.2, file: StaticString = #filePath,
                                  line: UInt = #line) async {
        var added: Set<String> = []
        let deadline = Date().addingTimeInterval(seconds)
        while Date() < deadline {
            await canvas.pump(0.1)
            added.formUnion(labels(canvas).subtracting(before))
        }
        XCTAssertTrue(added.isEmpty, "\(moment)：不应出现提示，多出 \(added)", file: file, line: line)
    }

    private func labels(_ canvas: A11yCanvas) -> Set<String> {
        Set(A11yTree.elements(canvas.root).filter { $0.id != Self.appleID && !$0.label.isEmpty }.map(\.label))
    }

    // MARK: - 没成功：警告

    /// 第三方返回错误（不是用户取消）。普通登录与从强更页进入的受限登录都有这个按钮。
    func testAuthorizationFailureShowsWarning() async throws {
        for entry in Entry.allCases {
            let (_, config) = try open(entry)
            let canvas = await show(LoginView(config: config))
            try await startApple(in: canvas)
            apple.complete(.failed)
            try await assertWarning("error.20004", config, in: canvas, "\(entry) 授权失败")
            XCTAssertTrue(requests("POST", Self.appleLogin).isEmpty, "\(entry)：没有凭证不该提交登录")
        }
    }

    /// 第三方一直不回应，等到本地上限。
    func testAuthorizationTimeoutShowsWarning() async throws {
        let (fixture, config) = try open()
        fixture.login.oauth.timeoutMillis = 1500
        let canvas = await show(LoginView(config: config))
        try await startApple(in: canvas)
        try await assertWarning("error.20004", config, in: canvas, "授权超时")
        XCTAssertTrue(apple.authorizing, "前提：第三方始终没有回应，提示来自超时")
        XCTAssertTrue(requests("POST", Self.appleLogin).isEmpty, "没有凭证不该提交登录")
    }

    /// 取授权尝试时被限流（42901）：还没拉起第三方。
    func testRateLimitShowsWarning() async throws {
        script.on("POST \(Self.attempts)", rateLimitWaitReply(retryAfter: 600))
        for entry in Entry.allCases {
            let (_, config) = try open(entry)
            let canvas = await show(LoginView(config: config))
            try await tapApple(in: canvas)
            try await assertWarning("error.42901", config, in: canvas, "\(entry) 限流")
            XCTAssertFalse(apple.authorizing, "\(entry)：限流时不该拉起授权")
        }
    }

    /// 授权成功、服务端没让登录：登录方式不可用（50305）与服务端错误（50001）。
    func testServerRejectionShowsWarning() async throws {
        for code in [50305, 50001] {
            script.fail("POST \(Self.appleLogin)", code)
            let (_, config) = try open()
            let canvas = await show(LoginView(config: config))
            try await startApple(in: canvas)
            apple.complete(Self.credential)
            try await assertWarning("error.\(code)", config, in: canvas, "服务端 \(code)")
        }
    }

    // MARK: - 不能误伤

    func testCancellationShowsNoNotice() async throws {
        let (fixture, config) = try open()
        let canvas = await show(LoginView(config: config))
        let before = labels(canvas)
        try await startApple(in: canvas)
        apple.complete(.cancelled)
        await assertNothingNew(in: canvas, since: before, "用户取消")
        XCTAssertNil(fixture.login.toast, "用户取消：App 层也不提示")
        let restored = await canvas.wait { nodes in
            nodes.contains { $0.id == Self.appleID && $0.isElement && !$0.traits.contains(.notEnabled) }
        }
        XCTAssertTrue(restored, "取消后按钮要能再点\(scene(canvas))")
    }

    func testSuccessShowsNoNotice() async throws {
        script.ok("POST \(Self.appleLogin)", "{\"user_id\":\"user-oauth\",\"is_new_user\":false,\"tokens\":"
            + "{\"access_token\":\"at-o\",\"refresh_token\":\"rt-o\",\"session_scope\":\"full\"}}")
        let (fixture, config) = try open()
        let canvas = await show(LoginView(config: config))
        let before = labels(canvas)
        try await startApple(in: canvas)
        apple.complete(Self.credential)
        await waitUntil("登录成功后没有关闭登录页") {
            !fixture.router.path.contains { $0.route == RoutePolicy.login }
        }
        await assertNothingNew(in: canvas, since: before, "登录成功")
        XCTAssertNil(fixture.login.toast, "登录成功：App 层也不提示")
    }

    /// 同一页面的另外两种提示，现在就是对的；也证明上面的看图办法认得出警告、不会把别的图标都当成警告。
    func testSmsFailureAndExpiredSessionKeepTheirIcons() async throws {
        script.fail("POST /v1/auth/sms-codes", 50001)
        let (_, sms) = try open()
        var canvas = await show(LoginView(config: sms))
        try await requestCode(Self.phoneA, in: canvas)
        let failed = sms.texts.format("error.50001", ["trace6": "6789ab"])
        let smsIcon = try await shownIcon(failed, in: canvas, "短信发送失败")
        XCTAssertEqual(smsIcon, .warning, "短信发送失败")

        let (_, expired) = try open()
        expired.sessionExpired = true
        canvas = await show(LoginView(config: expired), settle: 0.1)
        let expiredIcon = try await shownIcon(expired.texts.text(LoginKeys.sessionExpired), in: canvas, "会话过期")
        XCTAssertEqual(expiredIcon, .info, "会话过期是说明，不是警告")
    }
}
