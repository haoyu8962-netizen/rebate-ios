import DesignSystem
import SwiftUI
import UIKit
import XCTest

/// 用真实文字的像素边界判断居中，避免标题容器占满整行掩盖实际偏移。
@MainActor
final class NavBarLayoutTests: XCTestCase {
    func testBackOnlyKeepsTitleVisuallyCentered() async throws {
        try await check(close: false)
    }

    func testBackAndCloseKeepTitleCenteredWithBothTargets() async throws {
        try await check(close: true)
    }

    private func check(close: Bool) async throws {
        try A11yTree.enable(self)
        for size in [DynamicTypeSize.large, .accessibility5] {
            let width: CGFloat = size == .large ? 390 : 320
            let bar = navigation(close: close)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                .background(Color.white)
            let canvas = A11yCanvas(AnyView(bar), width: width, height: 350, size: size)
            defer { canvas.close() }
            let ready = await canvas.wait { nodes in
                nodes.contains { $0.isHeader && $0.label == "提现" && !$0.frame.isEmpty }
            }
            XCTAssertTrue(ready, "\(size) 缺少标题")
            let window = canvas.window
            let nodes = A11yTree.elements(window)
            let header = try XCTUnwrap(nodes.first { $0.label == "提现" && $0.isHeader })
            let pixels = ProductVisualPixels(ProductVisualRender.image(window))
            let title = try titleInk(pixels, in: window.convert(header.frame, from: nil as UIWindow?))
            XCTAssertEqual(window.bounds.width, width, accuracy: 0.01)
            XCTAssertEqual(title.midX, window.bounds.midX, accuracy: 1.5, "\(size) 标题应在窗口中心")
            let back = try target("返回", in: nodes, window: window)
            XCTAssertLessThanOrEqual(back.maxX, title.minX, "\(size) 返回不能覆盖标题")
            if close {
                let trailing = try target("关闭", in: nodes, window: window)
                XCTAssertLessThanOrEqual(title.maxX, trailing.minX, "\(size) 关闭不能覆盖标题")
                XCTAssertFalse(back.intersects(trailing))
            } else {
                XCTAssertEqual(nodes.filter(\.isButton).count, 1, "空尾槽不应出现可操作元素")
            }
        }
    }

    @ViewBuilder
    private func navigation(close: Bool) -> some View {
        if close {
            // 与 WebScreens 的文字关闭按钮相同，不在测试里额外撑大命中区。
            NavBar(title: "提现", backLabel: "返回", onBack: {}, trailing: {
                Button {} label: {
                    Text(verbatim: "关闭")
                        .couliFont(.footnote)
                        .foregroundColor(CouliColor.textPrimary)
                }
            })
        } else {
            NavBar(title: "提现", backLabel: "返回")
        }
    }

    private func target(_ label: String, in nodes: [A11yNode], window: UIWindow) throws -> CGRect {
        let matched = nodes.filter { $0.label == label && $0.isButton }
        XCTAssertEqual(matched.count, 1, label)
        let button = try XCTUnwrap(matched.first, label)
        let frame = window.convert(button.frame, from: nil as UIWindow?)
        XCTAssertGreaterThanOrEqual(frame.width, 44, label)
        XCTAssertGreaterThanOrEqual(frame.height, 44, label)
        XCTAssertTrue(window.bounds.contains(frame), "\(label) 命中区应完全在屏幕内")
        return frame
    }

    private func titleInk(_ pixels: ProductVisualPixels, in rect: CGRect) throws -> CGRect {
        let ink = ProductVisualPixels.RGB(CouliColor.textPrimary, dark: false)
        let scale = pixels.scale
        let minX = max(0, Int((rect.minX * scale).rounded(.down)))
        let maxX = min(pixels.width, Int((rect.maxX * scale).rounded(.up)))
        let minY = max(0, Int((rect.minY * scale).rounded(.down)))
        let maxY = min(pixels.height, Int((rect.maxY * scale).rounded(.up)))
        guard minX < maxX, minY < maxY else {
            XCTFail("标题不在截图内 \(rect)")
            return .zero
        }
        let columns = (minX..<maxX).filter { column in
            (minY..<maxY).contains { pixels.color(px: column, $0).near(ink, tolerance: 25) }
        }
        let left = try XCTUnwrap(columns.first, "看不到标题文字")
        let right = try XCTUnwrap(columns.last)
        return CGRect(x: CGFloat(left) / scale, y: rect.minY,
                      width: CGFloat(right - left + 1) / scale, height: rect.height)
    }
}
