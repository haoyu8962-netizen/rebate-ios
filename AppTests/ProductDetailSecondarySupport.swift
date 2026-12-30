@testable import Couli
import DesignSystem
import Foundation
import SwiftUI
import UIKit
import XCTest

/// 商品详情 R4：首屏入口与它打开的二级页（优惠明细、价格与返利说明）的取样工具。
/// 只经读屏元素点入口，读二级页里真正渲染的元素、测量和截图；不读生产状态，也不限定二级页用系统半屏还是页内浮层。
@MainActor
struct ProductSecondaryPage {
    let nodes: [A11yNode]
    /// 读屏依次停留的文字。
    let labels: [String]
    /// 二级页在窗口里的框。
    let frame: CGRect
    /// 系统半屏的屏上宽 ÷ 布局宽（medium 档会整体缩小，见 StepUpVisualTestCase）；页内浮层为 1。
    let scale: CGFloat
    let image: UIImage

    var text: String {
        labels.joined(separator: "\n")
    }

    /// 按朗读顺序出现的全部数字。
    var numbers: [String] {
        Self.numbers(in: text)
    }

    /// 只剔除这张卡的完整商品名和 R4 的整行有效期，规格数字不能误判为金额。
    /// 有效期须独占一行，避免忽略同一行额外出现的价格。
    func textWithoutTitleAndExpiry(_ title: String) -> String {
        labels.filter {
            $0.wholeMatch(of: #/有效期至 (?:[0-9]{4}-)?[0-9]{2}-[0-9]{2} [0-9]{2}:[0-9]{2}/#) == nil
        }
        .joined(separator: "\n")
        .replacingOccurrences(of: title, with: "")
    }

    static func numbers(in text: String) -> [String] {
        text.matches(of: #/[0-9]+(?:\.[0-9]+)?/#).map { String($0.output) }
    }
}

enum ProductDetailEntry {
    static let coupon = "product.coupon"
    static let rebateInfo = "product.rebateInfo"
    static let couponSheet = "product.couponSheet"
}

extension ProductVisualTestCase {
    /// 首屏的可点入口：恰好一个、可用、命中区 ≥ 44。调用前须在挂页面之前 `A11yTree.enable`。
    @discardableResult
    func entry(_ id: String, on page: ProductVisualHost, file: StaticString = #filePath,
               line: UInt = #line) throws -> A11yNode {
        let window = try XCTUnwrap(page.window, file: file, line: line)
        let all = A11yTree.elements(window)
        let found = all.filter { $0.id == id && $0.isButton }
        XCTAssertEqual(found.count, 1, "首屏要有且只有一个入口 \(id)\n\(A11yTree.dump(all))", file: file, line: line)
        let node = try XCTUnwrap(found.first, file: file, line: line)
        XCTAssertFalse(node.traits.contains(.notEnabled), "\(id) 可点", file: file, line: line)
        XCTAssertFalse(node.label.isEmpty, "\(id) 有读屏名", file: file, line: line)
        XCTAssertGreaterThanOrEqual(node.frame.width, 44 - 0.01, "\(id) 命中宽 ≥ 44", file: file, line: line)
        XCTAssertGreaterThanOrEqual(node.frame.height, 44 - 0.01, "\(id) 命中高 ≥ 44", file: file, line: line)
        return node
    }

    func hasNode(_ id: String, on page: ProductVisualHost) throws -> Bool {
        try A11yTree.nodes(XCTUnwrap(page.window)).contains { $0.id == id }
    }

    /// 点首屏入口，等二级页（以【知道了】为准；给了 `marker` 时还要有这个标识）出现并稳定。
    /// 每次都核对二级页没有预估返后、取价时间与入账句。`large`：环境字号进不了系统半屏，200% 用例须改窗口特征。
    func openSecondary(
        _ id: String,
        marker: String? = nil,
        on page: ProductVisualHost,
        large: UIContentSizeCategory? = nil,
        file: StaticString = #filePath,
        line: UInt = #line
    ) async throws -> ProductSecondaryPage {
        let window = try XCTUnwrap(page.window, file: file, line: line)
        let before = Set(A11yTree.nodes(window).map { "\($0.id)|\($0.label)|\($0.frame)" })
        XCTAssertFalse(Self.secondaryShown(window, marker), "点之前不能已有二级页", file: file, line: line)
        if let large, #available(iOS 17.0, *) {
            window.traitOverrides.preferredContentSizeCategory = large
        }
        XCTAssertTrue(A11yTree.activate(try entry(id, on: page, file: file, line: line)), file: file, line: line)
        let shown = try await settle { Self.secondaryShown(window, marker) }
        XCTAssertTrue(shown, "点 \(id) 后没有出现二级页 \(marker ?? "")", file: file, line: line)
        // 不能要求等到商品图：二级页会压暗头图，等不到时宿主会重挂页面、把二级页关掉。
        let stable = await page.stableImage(expectImage: false, file: file, line: line)
        let image = try XCTUnwrap(stable, file: file, line: line)
        XCTAssertTrue(page.window === window, "取样期间没有重挂页面", file: file, line: line)

        let secondary: ProductSecondaryPage
        if let view = window.rootViewController?.presentedViewController?.view {
            let frame = view.convert(view.bounds, to: nil)
            secondary = ProductSecondaryPage(
                nodes: A11yTree.nodes(view), labels: A11yTree.stops(view).map { $0.accessibilityLabel ?? "" },
                frame: frame, scale: view.bounds.width > 0 ? frame.width / view.bounds.width : 1, image: image
            )
        } else {
            // 页内浮层：点开之后才有的元素就是二级页
            let nodes = A11yTree.nodes(window).filter { !before.contains("\($0.id)|\($0.label)|\($0.frame)") }
            let frame = nodes.map(\.frame).reduce(CGRect.null) { $0.union($1) }
            secondary = ProductSecondaryPage(nodes: nodes, labels: nodes.filter(\.isElement).map(\.label),
                                             frame: frame, scale: 1, image: image)
        }
        XCTAssertFalse(secondary.labels.isEmpty, "前提：读得到二级页文字", file: file, line: line)
        XCTAssertNil(page.probes["product.amount.estNet"], "预估返后不移到二级页（BR-PRICE-09）", file: file, line: line)
        for term in ["返后", "取价", AppSearchTexts().text("product.settle_note")] {
            XCTAssertFalse(term.isEmpty, "前提：文案取得到", file: file, line: line)
            XCTAssertFalse(secondary.text.contains(term), "二级页不能出现「\(term)」\n\(secondary.text)",
                           file: file, line: line)
        }
        return secondary
    }

    private static func secondaryShown(_ window: UIWindow, _ marker: String?) -> Bool {
        let nodes = A11yTree.nodes(window)
        let dismissible = nodes.contains { $0.isElement && $0.isButton && $0.label == "知道了" }
        return dismissible && (marker.map { id in nodes.contains { $0.id == id } } ?? true)
    }

    /// 点【知道了】关闭；关闭后回到同一张详情，购买仍可点。
    func closeSecondary(_ secondary: ProductSecondaryPage, on page: ProductVisualHost,
                        file: StaticString = #filePath, line: UInt = #line) async throws {
        let window = try XCTUnwrap(page.window, file: file, line: line)
        let close = try XCTUnwrap(secondary.nodes.first { $0.isElement && $0.isButton && $0.label == "知道了" },
                                  "缺【知道了】\n\(A11yTree.dump(secondary.nodes))", file: file, line: line)
        XCTAssertFalse(close.traits.contains(.notEnabled), "【知道了】须可用", file: file, line: line)
        XCTAssertGreaterThanOrEqual(close.frame.width, 44 - 0.01, "【知道了】命中宽 ≥ 44", file: file, line: line)
        XCTAssertGreaterThanOrEqual(close.frame.height, 44 - 0.01, "【知道了】命中高 ≥ 44", file: file, line: line)
        assertInside(close.frame, window.bounds, "【知道了】在屏内", file: file, line: line)
        XCTAssertTrue(A11yTree.activate(close), file: file, line: line)
        let closed = try await settle {
            !Self.secondaryShown(window, nil) && window.rootViewController?.presentedViewController == nil
        }
        XCTAssertTrue(closed, "【知道了】没有关闭二级页", file: file, line: line)
        let buy = A11yTree.elements(window).first { $0.id == "product.buy" && $0.isButton }
        XCTAssertFalse(try XCTUnwrap(buy, file: file, line: line).traits.contains(.notEnabled), file: file, line: line)
    }

    /// 首屏不该出现的内容。`card` 用来取这张卡自己的券前价与预估返后，防止换个写法露出来。
    func assertFirstScreenOmitsSecondary(_ page: ProductVisualHost, card: [String: Any], stale: Bool = false,
                                         name: String, file: StaticString = #filePath,
                                         line: UInt = #line) throws {
        let elements = try A11yTree.elements(XCTUnwrap(page.window, file: file, line: line))
        XCTAssertTrue(elements.contains { $0.id == "product.buy" }, "\(name)：前提，读屏树已建好", file: file, line: line)
        XCTAssertNotNil(page.probes["product.card"], "\(name)：前提，测量已上报", file: file, line: line)
        for id in ["product.amount.before", "product.amount.coupon", "product.amount.final",
                   "product.amount.estNet", "product.disclaimer"] {
            XCTAssertNil(page.probes[id], "\(name)：首屏不显示 \(id)", file: file, line: line)
        }
        let texts = AppSearchTexts()
        var banned = ["price_basis", "price_basis.general", "rebate_estimate", "product.settle_note"].map(texts.text)
        XCTAssertFalse(banned.contains(""), "前提：口径句文案取得到", file: file, line: line)
        banned += ["返后", "券前", "无券"]
        if let fen = card["est_net_price_fen"] as? Int {
            banned.append(Self.digits(fen))
        }
        if let fen = card["price_fen"] as? Int, let coupon = card["coupon_fen"] as? Int, coupon > 0 {
            banned.append(Self.digits(fen))
        }
        if !stale {
            banned.append("取价")
            XCTAssertNil(page.probes["product.fetchedAt"], "\(name)：正常态不显示取价", file: file, line: line)
        }
        for term in banned {
            XCTAssertFalse(elements.contains { $0.label.contains(term) },
                           "\(name)：首屏不能出现「\(term)」\n\(A11yTree.dump(elements))", file: file, line: line)
        }
        XCTAssertFalse(elements.contains { $0.label == "有券" }, "\(name)：券额入口代替「有券」标签", file: file, line: line)
    }

    /// 不带符号的金额数字（「¥46.78」与读屏「46.78 元」都包含它）。
    static func digits(_ fen: Int) -> String {
        CouliFormat.money(fen: Int64(fen)).replacingOccurrences(of: "¥", with: "")
    }

    private func settle(_ condition: () throws -> Bool) async throws -> Bool {
        let clock = ContinuousClock()
        let end = clock.now.advanced(by: .seconds(6))
        while clock.now < end {
            if try condition() {
                return true
            }
            try await Task.sleep(for: .milliseconds(100))
        }
        return try condition()
    }
}
