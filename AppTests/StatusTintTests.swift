@testable import Couli
import DesignSystem
import Foundation
@testable import Login
import Router
import SwiftUI
import UIKit
@testable import Web
import XCTest

/// LINT-STYLE-ios ③：警示、错误的浅底用状态底色令牌，不拿状态字色叠透明度代替（叠出来的不是验收过对比度的那一对颜色，令牌换值时也不跟着变）。
/// 渲染生产视图、数令牌底色的像素；旧写法叠出来的颜色与令牌差十个色阶以上，容差 3 分得开（`testJudgeRejectsOldTint` 自证）。
@MainActor
enum StatusTintJudge {
    static let size = CGSize(width: 390, height: 420)

    /// `color` 在整张图里占的比例。
    static func share(_ view: some View, of color: Color, dark: Bool) async -> Double {
        let page = VStack { view }.padding(CouliSpacing.s4)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            .background(CouliColor.backgroundCanvas)
        let (image, _) = await ProductVisualRender.standalone(page, size: size, dark: dark)
        let pixels = ProductVisualPixels(image)
        let wanted = ProductVisualPixels.RGB(color, dark: dark)
        let hits = pixels.count(in: CGRect(origin: .zero, size: size), step: 2) { $0.near(wanted, tolerance: 3) }
        return Double(hits) / Double(pixels.width * pixels.height)
    }
}

@MainActor
final class StatusTintTests: MeTestCase {
    override func setUpWithError() throws {
        try super.setUpWithError()
        UserDefaultsPendingBackend().delete()
        script.ok("POST /v1/auth/oauth-attempts", DigitsBindScript.attempt)
        script.ok("POST /v1/auth/login/wechat", DigitsBindScript.login)
        script.install()
    }

    override func tearDown() {
        UserDefaultsPendingBackend().delete()
        super.tearDown()
    }

    /// 换号待确认卡的警示条。
    func testBindPendingBarUsesWarningBackground() async throws {
        let fixture = make(account: nil)
        let entry = try await digitsBindEntry(fixture)
        let card = BindPendingCard(
            key: "pending-key-1",
            maskedPhone: "138****5678",
            submittedAtMillis: 1_760_236_200_000
        )
        for dark in [false, true] {
            let view = BindPendingCardView(card: card, controller: entry.controller, texts: fixture.login.texts)
            let share = await StatusTintJudge.share(view, of: CouliColor.statusWarningBackground, dark: dark)
            XCTAssertGreaterThan(share, 0.1, "警示条底色不是 status.warning.background（\(dark ? "深" : "浅")）")
        }
    }

    /// 第三方页深底标题栏的副标题：直接用反白字色，不叠透明度。
    func testExternalDarkBarSecondaryTextIsOpaqueInverse() {
        let shown = ProductVisualPixels.RGB(ExternalNavStyle.dark.secondary, dark: false)
        XCTAssertEqual(shown, ProductVisualPixels.RGB(CouliColor.textInverse, dark: false))
        XCTAssertEqual(UIColor(ExternalNavStyle.dark.secondary).cgColor.alpha, 1)
        let bar = ProductVisualPixels.RGB(ExternalNavStyle.dark.background, dark: false)
        XCTAssertGreaterThanOrEqual(SettingsVisualJudge.contrast(shown, bar), 4.5)
    }

    /// APP-04。第三方页深底标题栏不能在深色模式下把背景解析成浅色文字令牌。
    func testExternalHostAndSubtitleRemainLegibleInBothAppearances() {
        for dark in [false, true] {
            for style in [ExternalNavStyle.light, .dark] {
                let background = ProductVisualPixels.RGB(style.background, dark: dark)
                for text in [style.foreground, style.secondary] {
                    let foreground = ProductVisualPixels.RGB(text, dark: dark)
                    XCTAssertGreaterThanOrEqual(
                        SettingsVisualJudge.contrast(foreground, background), 4.5,
                        "nav_style=\(style.rawValue), dark=\(dark)"
                    )
                }
            }
        }
    }

    /// 错误浅底上的图标、正文、链接在浅深两态都读得清（警告底那一对在 SettingsVisualPaletteTests）。
    func testContrastOnErrorBackground() {
        let background = CouliColor.token("status.error.background")
        for (name, ink) in [("错误色图标", CouliColor.statusErrorText), ("正文", CouliColor.textPrimary),
                            ("动作文字", CouliColor.textLink), ("关闭图标", CouliColor.textSecondary)] {
            for dark in [false, true] {
                let ratio = SettingsVisualJudge.contrast(.init(ink, dark: dark), .init(background, dark: dark))
                XCTAssertGreaterThanOrEqual(ratio, 4.5, "\(name)（\(dark ? "深" : "浅")）对比度 \(ratio)")
            }
        }
    }

    func testJudgeRejectsOldTint() async {
        for (old, token) in [(CouliColor.statusWarningText.opacity(0.1), CouliColor.statusWarningBackground),
                             (CouliColor.statusErrorText.opacity(0.08), CouliColor.token("status.error.background"))] {
            for dark in [false, true] {
                let share = await StatusTintJudge.share(old.frame(height: 200), of: token, dark: dark)
                XCTAssertLessThan(share, 0.01, "旧写法的底色不应判过")
            }
        }
    }
}

extension ClipboardWiringTests {
    /// 剪贴板错误提示条。
    func testNoticeUsesErrorBackground() async {
        let fixture = make()
        let result = ClipboardResult(id: 1, origin: "test", kind: .notice("服务繁忙，请稍后再试"))
        for dark in [false, true] {
            let view = ClipboardResultView(clipboard: fixture.clipboard, result: result, style: .search)
            let share = await StatusTintJudge.share(view, of: CouliColor.token("status.error.background"), dark: dark)
            XCTAssertGreaterThan(share, 0.05, "提示条底色不是 status.error.background（\(dark ? "深" : "浅")）")
        }
    }
}
