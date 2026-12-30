@testable import Couli
import DesignSystem
import Router
import SwiftUI
import UIKit
import XCTest

/// UI-r4 短信登录首屏顶部的宿主：真实 LoginRouteView 与路由，铺满场景、用系统自己的安全区（不另垫假安全区）。
@MainActor
final class LoginTopAreaCanvas {
    /// 正常与 200% 沿用原判据的两档，另加 AX3。
    static let tiers = Array(BindPhoneLayoutCanvas.tiers.prefix(2))
        + [BindPhoneLayoutCanvas.Tier(name: "AX3", width: 390, size: .accessibility3)]

    let window: UIWindow
    private var hidden: [UIWindow] = []

    init(_ fixture: MeAppFixture, login: RouteDestination, size: DynamicTypeSize) throws {
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let page = LoginRouteView(destination: login)
            .environmentObject(fixture.router)
            .environmentObject(fixture.login)
            .environment(\.colorScheme, .light)
            .environment(\.dynamicTypeSize, size)
        window = UIWindow(windowScene: scene)
        window.frame = scene.coordinateSpace.bounds
        window.overrideUserInterfaceStyle = .light
        window.windowLevel = .alert + 1
        window.rootViewController = UIHostingController(rootView: page)
        hidden = scene.windows.filter { $0 !== window && !$0.isHidden }
        hidden.forEach { $0.isHidden = true }
        window.makeKeyAndVisible()
    }

    func close() {
        window.isHidden = true
        window.rootViewController = nil
        hidden.forEach { $0.isHidden = false }
        hidden = []
    }

    func pump(_ rounds: Int = 12) async {
        for _ in 0..<rounds {
            window.rootViewController?.view.setNeedsLayout()
            window.layoutIfNeeded()
            try? await Task.sleep(nanoseconds: 40_000_000)
        }
    }

    func node(_ id: String) throws -> A11yNode {
        let found = A11yTree.elements(window).filter { $0.id == id }
        XCTAssertEqual(found.count, 1, "\(id) 应恰有一个")
        return try XCTUnwrap(found.first, "没有 \(id)")
    }

    func frame(_ id: String) throws -> CGRect {
        try window.convert(node(id).frame, from: nil as UIWindow?)
    }

    /// 关闭键的实际命中框。SwiftUI 无障碍框可能比按钮每侧多 4pt（同 LoginAgreementLayoutTests），按较小值判。
    func closeTarget() throws -> CGRect {
        try frame("login.close").insetBy(dx: 4, dy: 4)
    }

    func scroll() throws -> UIScrollView {
        try XCTUnwrap(
            BindPhoneLayoutCanvas.all(window).compactMap { $0 as? UIScrollView }
                .filter { !($0 is UITextView) && !$0.isHidden }
                .max { $0.bounds.height < $1.bounds.height },
            "登录页没有滚动区"
        )
    }

    func pixels() throws -> LoginTopAreaPixels {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 2
        format.opaque = true
        format.preferredRange = .standard
        let image = UIGraphicsImageRenderer(bounds: window.bounds, format: format).image { _ in
            window.drawHierarchy(in: window.bounds, afterScreenUpdates: true)
        }
        return try LoginTopAreaPixels(raw: XCTUnwrap(BindPhoneLayoutPixels(image), "渲染失败"), size: window.bounds.size)
    }
}

/// 顶部像素读数（点坐标）。
struct LoginTopAreaPixels {
    /// 与绑手机页「可见分界」同一色差：超过 4 就算看得见。
    static let visible = 4
    /// 相邻 1pt 的色差。清晰文字远高于此，模糊、淡出或实底后的残留低于此。
    static let legible = 24

    let raw: BindPhoneLayoutPixels
    let size: CGSize

    private func difference(_ first: CGPoint, _ second: CGPoint) -> Int {
        BindPhoneLayoutPixels.distance(raw.rgb(first.x, first.y), raw.rgb(second.x, second.y))
    }

    /// 区域里最清晰的一处边缘（`excluded` 内不算）。
    func sharpest(in area: CGRect, excluding excluded: CGRect = .null) -> (contrast: Int, point: CGPoint) {
        var best = (contrast: 0, point: CGPoint.zero)
        for py in stride(from: max(area.minY, 0), to: min(area.maxY, size.height) - 1, by: 1) {
            for px in stride(from: max(area.minX, 0), to: min(area.maxX, size.width) - 1, by: 1) {
                let point = CGPoint(x: px, y: py)
                let next = [CGPoint(x: px + 1, y: py), CGPoint(x: px, y: py + 1)]
                guard !excluded.contains(point), !next.contains(where: excluded.contains) else { continue }
                let contrast = next.map { difference(point, $0) }.max() ?? 0
                if contrast > best.contrast {
                    best = (contrast, point)
                }
            }
        }
        return best
    }

    /// 两侧页边（原判据的 x = 6、宽 − 6）同时出现的细横线：与上、下 2pt 处都不同。底色平缓过渡不算线。
    func dividers(to bottom: CGFloat) -> [CGFloat] {
        stride(from: 2, through: bottom, by: 0.5).filter { row in
            [6, size.width - 6].allSatisfy { px in
                [row - 2, row + 2].allSatisfy {
                    difference(CGPoint(x: px, y: row), CGPoint(x: px, y: $0)) > Self.visible
                }
            }
        }
    }

    /// 区域里与 `reference` 处颜色不同的第一处。
    func firstMark(in area: CGRect, unlike reference: CGPoint) -> CGPoint? {
        for py in stride(from: area.minY, to: area.maxY, by: 0.5) {
            for px in stride(from: area.minX, to: area.maxX, by: 2) {
                let point = CGPoint(x: px, y: py)
                if difference(point, reference) > Self.visible {
                    return point
                }
            }
        }
        return nil
    }

    /// 标题上方高饱和像素（橙色 Logo 底）的外框。
    func logo(above bottom: CGFloat) -> CGRect {
        var box = CGRect.null
        for py in stride(from: 0, to: bottom, by: 0.5) {
            for px in stride(from: 0, to: size.width, by: 0.5) {
                let color = raw.rgb(px, py)
                if (color.max() ?? 0) - (color.min() ?? 0) > 100 {
                    box = box.union(CGRect(x: px, y: py, width: 0.5, height: 0.5))
                }
            }
        }
        return box
    }
}

/// 短信登录首屏顶部判据。
@MainActor
struct LoginTopAreaJudge {
    let canvas: LoginTopAreaCanvas
    let tier: BindPhoneLayoutCanvas.Tier

    private var top: CGFloat {
        canvas.window.safeAreaInsets.top
    }

    /// 首屏只有独立关闭键：无设置、无横线、无空横栏，Logo 与标题完整露出。
    func checkFirstScreen() throws {
        let window = canvas.window.bounds
        let close = try canvas.closeTarget()
        let title = try canvas.frame("login.title")
        let subtitle = try canvas.frame("login.subtitle")
        XCTAssertGreaterThan(top, 0, "[\(tier)] 前提：窗口有系统顶部安全区")
        XCTAssertGreaterThanOrEqual(close.width, CouliHitTarget.minimum - 0.5, "[\(tier)] 关闭键宽 \(close)")
        XCTAssertGreaterThanOrEqual(close.height, CouliHitTarget.minimum - 0.5, "[\(tier)] 关闭键高 \(close)")
        XCTAssertGreaterThanOrEqual(close.minY, top - 0.5, "[\(tier)] 关闭键要在安全区内 \(close)")
        XCTAssertTrue(window.contains(close), "[\(tier)] 关闭键不能出屏 \(close)")

        let elements = A11yTree.elements(canvas.window)
        XCTAssertFalse(elements.contains { $0.id.contains("settings") || $0.label.contains("设置") },
                       "[\(tier)] 登录页不放设置入口")
        let buttons = elements.filter { $0.isButton && $0.frame.midY < title.minY }
        XCTAssertEqual(buttons.map(\.id), ["login.close"], "[\(tier)] 标题上方只有关闭键：\(buttons)")

        let pixels = try canvas.pixels()
        let logo = pixels.logo(above: title.minY)
        guard !logo.isNull else { return XCTFail("[\(tier)] 首屏看不到 Logo") }
        XCTAssertGreaterThanOrEqual(logo.height, CouliHitTarget.minimum - 0.5, "[\(tier)] Logo 被挡 \(logo)")
        XCTAssertEqual(logo.width, logo.height, accuracy: 2, "[\(tier)] Logo 不完整 \(logo)")
        XCTAssertEqual(logo.midX, window.midX, accuracy: 2, "[\(tier)] Logo 居中 \(logo)")
        XCTAssertGreaterThanOrEqual(logo.minY, close.maxY, "[\(tier)] Logo 不能进关闭栏 \(logo) / \(close)")
        XCTAssertLessThanOrEqual(logo.maxY, title.minY + 1, "[\(tier)] Logo 与标题不重叠")
        XCTAssertLessThanOrEqual(title.minY, subtitle.minY, "[\(tier)] 标题在说明之前")
        for (name, text) in [("标题", title), ("说明", subtitle)] {
            XCTAssertTrue(window.contains(text), "[\(tier)] \(name)要在首屏内 \(text)")
            XCTAssertGreaterThan(pixels.sharpest(in: text).contrast, 2 * LoginTopAreaPixels.legible,
                                 "[\(tier)] \(name)在首屏要看得清")
        }

        // 关闭键上方、下方都不能再夹一条空横栏
        XCTAssertLessThan(close.minY - top, CouliHitTarget.minimum, "[\(tier)] 关闭键上方多出空横栏")
        XCTAssertLessThan(logo.minY - close.maxY, CouliHitTarget.minimum, "[\(tier)] 关闭键与 Logo 之间多出空横栏")
        XCTAssertEqual(pixels.dividers(to: title.minY), [], "[\(tier)] 首屏顶部不能有横线")
        // 关闭键玻璃阴影约 32pt，让开后右侧整片应与页面底色相同
        let left = close.maxX + CouliSpacing.s12
        let area = CGRect(x: left, y: 0, width: window.width - left, height: logo.minY - 1)
            .intersection(CGRect(x: 0, y: 0, width: window.width, height: close.maxY + CouliSpacing.s2))
        let mark = pixels.firstMark(in: area, unlike: CGPoint(x: window.width - 6, y: title.midY))
        XCTAssertNil(mark, "[\(tier)] 关闭键右侧有多余的底栏、线或控件")
        checkGlyph(pixels, close, "首屏")
    }

    /// 真实滚动：把标题、说明依次停在状态栏和关闭键的高度，关闭栏里都读不出内容，关闭键不动，最后点它能退出。
    func checkScrolled(router: Router) async throws {
        let before = try (title: canvas.frame("login.title"), subtitle: canvas.frame("login.subtitle"))
        let close = try canvas.closeTarget()
        let scroll = try canvas.scroll()
        let furthest = before.subtitle.midY - top / 2
        let rest = scroll.contentOffset.y
        // 内容在高屏上可能不满一屏。按缺口缩短窗口（同横屏、小屏）得到真实滚动余量，不越界摆位置
        let missing = furthest + CouliSpacing.s6 - scrollRoom(scroll, rest) + canvas.window.safeAreaInsets.bottom
        canvas.window.frame.size.height -= max(missing, 0)
        await canvas.pump()
        XCTAssertEqual(scroll.contentOffset.y, rest, accuracy: 1, "[\(tier)] 前提：缩短窗口后仍停在顶部")
        let room = scrollRoom(scroll, rest)
        XCTAssertGreaterThanOrEqual(room, furthest, "[\(tier)] 前提：页面能滚到要测的位置")
        XCTAssertGreaterThan(canvas.window.bounds.height, close.maxY + 2 * CouliHitTarget.minimum,
                             "[\(tier)] 前提：关闭栏下方还有内容区")
        XCTAssertEqual(try canvas.frame("login.title").minY, before.title.minY, accuracy: 1,
                       "[\(tier)] 前提：缩短窗口不改变顶部布局")
        let input = try XCTUnwrap(BindPhoneLayoutCanvas.all(canvas.window).first { $0 is UITextField })
        let inputTop = input.convert(input.bounds, to: canvas.window).minY

        for (name, text) in [("标题", before.title), ("说明", before.subtitle)] {
            for (place, target) in [("关闭键", close.midY), ("状态栏", top / 2)] {
                let moment = "[\(tier)] \(name)滚到\(place)高度"
                let shift = text.midY - target
                scroll.setContentOffset(CGPoint(x: 0, y: rest + shift), animated: false)
                await canvas.pump()
                // 滚动位置和真实输入框都移动了，证明文字此刻确实在关闭栏的位置
                XCTAssertEqual(scroll.contentOffset.y, rest + shift, accuracy: 1, moment)
                let moved = inputTop - input.convert(input.bounds, to: canvas.window).minY
                XCTAssertEqual(moved, shift, accuracy: 1, moment)
                try checkBand(close, moment)
            }
        }
        XCTAssertTrue(router.path.contains { $0.route == RoutePolicy.login }, "[\(tier)] 滚动不能退出登录")
        XCTAssertTrue(try A11yTree.activate(canvas.node("login.close")), "[\(tier)] 滚动后关闭键没有响应")
        await canvas.pump(4)
        XCTAssertFalse(router.path.contains { $0.route == RoutePolicy.login }, "[\(tier)] 滚动后点关闭应退出登录")
    }

    /// 从 `rest` 起还能往上滚多少。
    private func scrollRoom(_ scroll: UIScrollView, _ rest: CGFloat) -> CGFloat {
        scroll.contentSize.height + scroll.adjustedContentInset.bottom - scroll.bounds.height - rest
    }

    private func checkBand(_ close: CGRect, _ moment: String) throws {
        let now = try canvas.closeTarget()
        XCTAssertEqual(now.midX, close.midX, accuracy: 1, "\(moment)，关闭键不能移动")
        XCTAssertEqual(now.midY, close.midY, accuracy: 1, "\(moment)，关闭键不能移动")
        XCTAssertFalse(try canvas.node("login.close").traits.contains(.notEnabled), "\(moment)，关闭键要可用")
        let pixels = try canvas.pixels()
        let window = canvas.window.bounds
        let below = CGRect(x: 0, y: close.maxY, width: window.width, height: window.height - close.maxY)
        XCTAssertGreaterThan(pixels.sharpest(in: below).contrast, 2 * LoginTopAreaPixels.legible,
                             "\(moment)，前提：关闭栏下方的内容仍正常画出")
        let band = CGRect(x: 0, y: 0, width: window.width, height: close.maxY)
        let leak = pixels.sharpest(in: band, excluding: close.insetBy(dx: -6, dy: -6))
        XCTAssertLessThanOrEqual(leak.contrast, LoginTopAreaPixels.legible,
                                 "\(moment)，文字从关闭栏下透出：\(leak.point) 相邻色差 \(leak.contrast)")
        XCTAssertEqual(pixels.dividers(to: close.maxY + CouliSpacing.s2), [], "\(moment)，不能出现横线")
        checkGlyph(pixels, close, moment)
    }

    private func checkGlyph(_ pixels: LoginTopAreaPixels, _ close: CGRect, _ moment: String) {
        let glyph = CGRect(x: close.midX - 12, y: close.midY - 12, width: 24, height: 24)
        XCTAssertGreaterThan(pixels.sharpest(in: glyph).contrast, 2 * LoginTopAreaPixels.legible,
                             "[\(tier)] \(moment)，关闭图标要看得清")
    }
}
