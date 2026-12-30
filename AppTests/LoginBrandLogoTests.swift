@testable import Couli
import Foundation
import Router
import Session
import UIKit
import XCTest

/// FU-IOS-LOGIN-LOGO（D10-2730，D10-2762 改口径；尺寸按 UI-r4 登录稿更新）守卫：登录页手机号步用组件库应用图标式 Logo
/// `CouliLogo(.appIcon)`，不在 Features 里自画「狸橙圆角方块 + 品牌字」，登录页也不用透明底 `.mark` / 横向 `.horizontal`。
/// 用哪个组件由源码守卫钉（去掉注释后匹配，工具同 ShellSystemTabBarSourceTests.stripComments）：Logo 对读屏隐藏，
/// 渲染后 UIKit 层级里也没有图片资源名可查。
/// 显示多大由真实登录页量像素（宿主与量法同 LoginTopAreaSupport）：尺寸随键盘变化，源码里不再是固定数字。
/// 资源本身（浅 / 深取图、底色）见 LoginBrandLogoAssetTests。
@MainActor
final class LoginBrandLogoTests: MeTestCase {
    /// UI-r4 唯一现行登录稿 batch4/login/login.css `.hero img`：64×64、水平居中。
    private static let logoSide: CGFloat = 64
    private static let loginDirectory = "Packages/Features/Sources/Login"

    override func setUpWithError() throws {
        try super.setUpWithError()
        UserDefaultsPendingBackend().delete()
    }

    override func tearDown() {
        UserDefaultsPendingBackend().delete()
        super.tearDown()
    }

    /// Features 源码里不得再有自定义品牌方块视图（`struct BrandMark` 之类），也不得用 `LoginKeys.brand` 文案画 Logo。
    func testFeaturesHaveNoHandDrawnBrandMark() throws {
        let root = try repositoryRoot()
        let patterns = [
            #"\bstruct\s+BrandMark\b"#,
            #"(?<![\w.])BrandMark\("#,
            #"\bLoginKeys\.brand\b"#,
        ]
        var found: [String] = []
        let directory = root.appendingPathComponent("Packages/Features/Sources")
        let walker = try XCTUnwrap(
            FileManager.default.enumerator(at: directory, includingPropertiesForKeys: nil),
            "读不到 Packages/Features/Sources"
        )
        for case let file as URL in walker where file.pathExtension == "swift" {
            let code = ShellSystemTabBarSourceTests.stripComments(try String(contentsOf: file, encoding: .utf8))
            for pattern in patterns where code.range(of: pattern, options: .regularExpression) != nil {
                found.append(file.path.replacingOccurrences(of: root.path + "/", with: "") + ": " + pattern)
            }
        }
        XCTAssertEqual(found, [], "登录页品牌标识改用组件库 CouliLogo，不自画方块写字（D10-2730）")
    }

    /// 手机号步（`var phoneStep`）必须用应用图标式 `CouliLogo(.appIcon)`（D10-2762）；键盘没弹起的首屏，Logo 实际显示
    /// 64×64、水平居中、完整露出（UI-r4 登录稿，Login-v2 的 56×56 作废），放大字号也不变。
    /// 键盘弹起时允许缩到 44pt 让内容够得着，不在本条判。
    func testPhoneStepUsesAppIconLogo() async throws {
        let step = try phoneStepSource()
        XCTAssertFalse(step.isEmpty, "前提：LoginView.swift 里找得到 var phoneStep")
        XCTAssertNotNil(step.range(of: #"(?<![\w.])CouliLogo\(\s*\.appIcon\s*\)"#, options: .regularExpression),
                        "手机号步要用组件库应用图标式 CouliLogo(.appIcon)（D10-2762）")
        XCTAssertNil(step.range(of: #"\.frame\(\s*width:\s*72\s*,\s*height:\s*72\s*\)"#, options: .regularExpression),
                     "手机号步不再保留旧 72×72 Logo 框")

        try A11yTree.enable(self)
        for tier in LoginTopAreaCanvas.tiers {
            let fixture = make(account: nil)
            XCTAssertEqual(fixture.router.open(RouteRequest(route: RoutePolicy.login, from: .inApp)).kind, .open)
            let login = try XCTUnwrap(fixture.router.path.last)
            let canvas = try LoginTopAreaCanvas(fixture, login: login, size: tier.size)
            defer { canvas.close() }
            await canvas.pump()
            try checkLogo(canvas, tier)
        }
    }

    /// 登录页（Packages/Features/Sources/Login 下全部源码）不得再用透明底主图形 `.mark`（含默认版式 `CouliLogo()`、
    /// 只给读屏文本的 `CouliLogo(accessibilityText:)`）或横向组合 `.horizontal`；「关于」等其他页的 `.mark` 不在此列。
    func testLoginPagesDoNotUseMarkOrHorizontalLogo() throws {
        let root = try repositoryRoot()
        let patterns = [
            #"(?<![\w.])CouliLogo\(\s*\.mark\b"#,
            #"(?<![\w.])CouliLogo\(\s*\.horizontal\b"#,
            #"(?<![\w.])CouliLogo\(\s*\)"#,
            #"(?<![\w.])CouliLogo\(\s*accessibilityText:"#,
            #"CouliLogoVariant\.(mark|horizontal)\b"#,
        ]
        var found: [String] = []
        let directory = root.appendingPathComponent(Self.loginDirectory)
        let walker = try XCTUnwrap(
            FileManager.default.enumerator(at: directory, includingPropertiesForKeys: nil),
            "读不到 \(Self.loginDirectory)"
        )
        for case let file as URL in walker where file.pathExtension == "swift" {
            let code = ShellSystemTabBarSourceTests.stripComments(try String(contentsOf: file, encoding: .utf8))
            for pattern in patterns where code.range(of: pattern, options: .regularExpression) != nil {
                found.append(file.path.replacingOccurrences(of: root.path + "/", with: "") + ": " + pattern)
            }
        }
        XCTAssertEqual(found, [], "登录页 Logo 统一用应用图标式 .appIcon，不用 .mark / .horizontal（D10-2762）")
    }

    // MARK: 工具

    /// 量标题上方橙色 Logo 底的外框。像素按 0.5pt 取样，边长与居中各留 1pt 余量（56、72、44 都落在外面）。
    private func checkLogo(_ canvas: LoginTopAreaCanvas, _ tier: BindPhoneLayoutCanvas.Tier) throws {
        XCTAssertFalse(BindPhoneLayoutCanvas.all(canvas.window).contains { $0.isFirstResponder && $0 is UITextInput },
                       "[\(tier)] 前提：首屏没有输入框在编辑，键盘没有弹起")
        let window = canvas.window.bounds
        let close = try canvas.closeTarget()
        let title = try canvas.frame("login.title")
        let logo = try canvas.pixels().logo(above: title.minY)
        guard !logo.isNull else { return XCTFail("[\(tier)] 首屏看不到 Logo") }
        XCTAssertEqual(logo.width, Self.logoSide, accuracy: 1, "[\(tier)] 首屏 Logo 宽应为 64pt（UI-r4）\(logo)")
        XCTAssertEqual(logo.height, Self.logoSide, accuracy: 1, "[\(tier)] 首屏 Logo 高应为 64pt（UI-r4）\(logo)")
        XCTAssertEqual(logo.midX, window.midX, accuracy: 1, "[\(tier)] 首屏 Logo 要水平居中 \(logo)")
        XCTAssertTrue(window.contains(logo), "[\(tier)] 首屏 Logo 要完整在屏内 \(logo)")
        XCTAssertGreaterThanOrEqual(logo.minY, close.maxY, "[\(tier)] Logo 不能进关闭栏 \(logo) / \(close)")
        // 量取范围止于标题上沿：Logo 若伸到标题后面，外框会贴住上沿
        XCTAssertLessThan(logo.maxY, title.minY - 1, "[\(tier)] Logo 与标题之间要留空 \(logo) / \(title)")
    }

    private func repositoryRoot() throws -> URL {
        var directory = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        while !FileManager.default.fileExists(atPath: directory.appendingPathComponent("contract.lock").path) {
            let parent = directory.deletingLastPathComponent()
            guard parent.path != directory.path else { throw XCTSkip("找不到仓库根（contract.lock）") }
            directory = parent
        }
        return directory
    }

    /// LoginView.swift（去注释）里 `var phoneStep` 到下一个同级成员（4 格缩进的 var / func / @ViewBuilder）之间的源码。
    private func phoneStepSource() throws -> String {
        let file = try repositoryRoot().appendingPathComponent(Self.loginDirectory + "/LoginView.swift")
        let code = ShellSystemTabBarSourceTests.stripComments(try String(contentsOf: file, encoding: .utf8))
        guard let start = code.range(of: "var phoneStep") else { return "" }
        let rest = code[start.upperBound...]
        let end = rest.range(of: #"\n    (var|func|@ViewBuilder|private|static|public)\s"#,
                             options: .regularExpression)?.lowerBound ?? rest.endIndex
        return String(code[start.lowerBound..<end])
    }
}
