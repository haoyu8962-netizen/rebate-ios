@testable import DesignSystem
import Foundation
import Generated
import XCTest

/// DSX-127：「我的」和「钱包」主卡上的提现按钮。按下时仍从按钮样式取得实际字色与底色。
@MainActor
final class InverseButtonContrastTests: XCTestCase {
    private typealias Palette = TokenDarkResolutionTests
    private typealias RGBA = Palette.RGBA

    func testLightDefaultTextContrast() throws {
        try checkContrast(dark: false, pressed: false)
    }

    func testLightPressedTextContrast() throws {
        try checkContrast(dark: false, pressed: true)
    }

    func testDarkDefaultTextContrast() throws {
        try checkContrast(dark: true, pressed: false)
    }

    func testDarkPressedTextContrast() throws {
        try checkContrast(dark: true, pressed: true)
    }

    func testDisabledButtonKeepsDisabledColorsInBothAppearances() throws {
        for dark in [false, true] {
            let text = try token("button.primary.disabled.text", dark: dark)
            let background = try token("button.primary.disabled.background", dark: dark)
            for pressed in [false, true] {
                let pair = colors(dark: dark, enabled: false, pressed: pressed)
                let state = "dark=\(dark), pressed=\(pressed)"
                XCTAssertTrue(pair.text.isClose(to: text), "禁用字色发生变化，\(state)")
                XCTAssertTrue(pair.background.isClose(to: background), "禁用底色发生变化，\(state)")
            }
        }
    }

    private func colors(dark: Bool, enabled: Bool, pressed: Bool) -> (text: RGBA, background: RGBA) {
        let style = CouliButtonStyle(kind: .inverse, size: .regular, enabled: enabled)
        let text = CouliButtonStyle.foreground(kind: style.kind, enabled: style.enabled, pressed: pressed)
        return (Palette.resolve(text, dark: dark), Palette.resolve(style.background(pressed: pressed), dark: dark))
    }

    private func token(_ key: String, dark: Bool) throws -> RGBA {
        let table = dark ? DesignTokens.colorsDark : DesignTokens.colors
        return try XCTUnwrap(table[key].flatMap(Palette.expected), "找不到有效的颜色令牌 \(key)")
    }

    private func checkContrast(dark: Bool, pressed: Bool, file: StaticString = #filePath, line: UInt = #line) throws {
        let pair = colors(dark: dark, enabled: true, pressed: pressed)
        let card = try token("rebate.solid.background", dark: dark)
        let background = composite(pair.background, over: card)
        let text = composite(pair.text, over: background)
        let ink = luminance(text)
        let fill = luminance(background)
        let ratio = (max(ink, fill) + 0.05) / (min(ink, fill) + 0.05)
        XCTAssertGreaterThanOrEqual(ratio, 4.5, "dark=\(dark), pressed=\(pressed)，字色 \(text)，底色 \(background)",
                                    file: file, line: line)
    }

    /// 若按压反馈带透明度，先叠到实际主卡底，再将文字叠到按钮底。
    private func composite(_ paint: RGBA, over base: RGBA) -> RGBA {
        func channel(_ value: Double, _ behind: Double) -> Double {
            value * paint.alpha + behind * (1 - paint.alpha)
        }
        return RGBA(red: channel(paint.red, base.red), green: channel(paint.green, base.green),
                    blue: channel(paint.blue, base.blue), alpha: 1)
    }

    private func luminance(_ color: RGBA) -> Double {
        func linear(_ value: Double) -> Double {
            value <= 0.04045 ? value / 12.92 : pow((value + 0.055) / 1.055, 2.4)
        }
        return 0.2126 * linear(color.red) + 0.7152 * linear(color.green) + 0.0722 * linear(color.blue)
    }
}
