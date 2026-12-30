import DesignSystem
import Foundation
import SwiftUI
import UIKit
import XCTest

/// FU-IOS-A11Y-02（组件层）：DS `CouliSheet` 根上接读屏「返回」手势，与关闭键走同一个出口（`onClose`）；一次擦除只关一次。
/// 页面层（搜索价格、订单平台 / 月份、钱包 / 提现问号）见各页用例。拦截设施自检也放这里（与业务页无关的最小场景）。
@MainActor
final class A11yComponentTests: XCTestCase {
    private final class Counter {
        var value = 0
    }

    func testCouliSheetEscapeGoesThroughOnClose() async throws {
        try A11yTree.enable(self)
        let closed = Counter()
        let view = Color.clear.couliSheet(isPresented: true, dismissOnScrim: nil) {
            CouliSheet(title: "半屏标题", closeLabel: "关闭", onClose: { closed.value += 1 },
                       content: { Text(verbatim: "正文").accessibilityIdentifier("a11y.sheet.body") },
                       actions: { EmptyView() })
        }
        let canvas = A11yCanvas(AnyView(view))
        defer { canvas.close() }
        let ready = await canvas.wait { $0.contains { $0.id == "a11y.sheet.body" } }
        XCTAssertTrue(ready, "半屏正文没进无障碍树")
        let body = try XCTUnwrap(A11yTree.node("a11y.sheet.body", in: canvas.root))
        XCTAssertTrue(A11yTree.escape(from: body.object), "CouliSheet 没有接住读屏「返回」手势")
        await canvas.pump(0.3)
        XCTAssertEqual(closed.value, 1, "擦除走 onClose，且只走一次")
    }

    /// 设施自检：拦截装得上、DS 礼貌播报拦得到、读屏开关替身生效、还原后不再记录。
    func testPostTapSelfCheck() {
        A11yAudit.installTap(self, voiceOver: true)
        UIAccessibility.post(notification: .announcement, argument: "测试包内直接播报")
        XCTAssertTrue(A11yPostTap.announcements.contains { $0.text == "测试包内直接播报" && !$0.queued })
        A11yPostTap.uninstall()
        XCTAssertFalse(UIAccessibility.isVoiceOverRunning, "还原后读屏开关回到真实值（模拟器没有读屏）")
    }
}

extension A11yComponentTests {
    private final class PanelState: ObservableObject {
        @Published var sheet = false
        @Published var panel = false
    }

    private struct LayeredContent: View {
        @ObservedObject var state: PanelState

        private func close() {
            state.sheet = false
        }

        var body: some View {
            VStack {
                Button("返回") {}.accessibilityIdentifier("demo.back")
                GeometryReader { _ in
                    VStack {
                        ScrollView {
                            Text("商品名称").accessibilityIdentifier("demo.name")
                        }
                        Button("购买") {}.accessibilityIdentifier("demo.buy")
                    }
                }
            }
            .couliSheet(isPresented: state.sheet, dismissOnScrim: nil) {
                CouliSheet(title: "授权", closeLabel: "关闭", onClose: close, content: {
                    Text("授权说明").accessibilityIdentifier("demo.auth")
                }, actions: {
                    Button("去授权") {}.accessibilityIdentifier("demo.go")
                })
            }
            .couliPanel(isPresented: state.panel) {
                Button("取消") { state.panel = false }.accessibilityIdentifier("demo.cancel")
            }
            .couliPanel(isPresented: false) { EmptyView() }
        }
    }

    func testModalFocusFollowsTopPanelAndRestoresUnderlyingContent() async throws {
        try A11yTree.enable(self)
        let state = PanelState()
        let canvas = A11yCanvas(AnyView(LayeredContent(state: state)))
        defer { canvas.close() }
        let page: Set = ["demo.back", "demo.name", "demo.buy"]
        let sheet: Set = ["demo.auth", "demo.go"]
        let panel: Set = ["demo.cancel"]
        func check(_ expected: Set<String>, line: UInt = #line) async {
            await canvas.pump(0.6)
            let ids = A11yTree.elements(canvas.root).map(\.id).filter { $0.hasPrefix("demo.") }
            XCTAssertEqual(Set(ids), expected, line: line)
            XCTAssertEqual(ids.count, expected.count, line: line)
        }
        await check(page)
        state.sheet = true
        await check(sheet)
        state.panel = true
        await check(panel)
        state.panel = false
        await check(sheet)
        state.sheet = false
        await check(page)
        state.panel = true
        await check(panel)
        state.panel = false
        await check(page)
    }
}
