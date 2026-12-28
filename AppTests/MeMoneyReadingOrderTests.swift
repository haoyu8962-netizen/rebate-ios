@testable import Couli
import DesignSystem
import Foundation
import Me
import MeCore
import Router
import SwiftUI
import UIKit
import XCTest

/// 只读真实 MeTabRouteView。按 UIKit 暴露的容器顺序遍历停靠点，既不按坐标重新排序，也不钻进已合并的元素。
/// 与 MeVisualUITests 的 XCUI 快照、真机 VoiceOver 走查分开留证。这里只验证应用进程内公开的无障碍树。
@MainActor
final class MeMoneyReadingOrderTests: MeVisualTestCase {
    private let memberBar = ["我的", "消息中心", "设置"]
    private let identity = ["凑狸用户", "邀请人：已绑定", "我的邀请码 K7M3QX", "复制我的邀请码"]
    private let guide = ["通知没有开启，跟单和提现到账的消息可能收不到。去开启", "关闭提示"]
    private let guestCard = ["还没有登录", "登录后可以查看返利、提现和邀请好友", "登录 / 注册"]
    private let grid = ["订单与钱包", "我的订单", "提现记录", "余额流水", "推广与邀请", "邀请好友",
                        "更多服务", "帮助中心", "联系客服", "授权管理"]

    func testMemberW390VisibleThenHiddenInSameWindow() async throws {
        try await member(width: 390, size: .large, guideVisible: false)
    }

    func testMemberAX3W320VisibleThenHiddenInSameWindow() async throws {
        try await member(width: 320, size: .accessibility3, guideVisible: false)
    }

    func testMemberW390HiddenWithGuide() async throws {
        try await member(width: 390, size: .large, guideVisible: true)
    }

    func testMemberAX3W320HiddenWithGuide() async throws {
        try await member(width: 320, size: .accessibility3, guideVisible: true)
    }

    func testGuestW390() async throws {
        try await guest(width: 390, size: .large)
    }

    func testGuestAX3W320() async throws {
        try await guest(width: 320, size: .accessibility3)
    }

    private func member(width: CGFloat, size: DynamicTypeSize, guideVisible: Bool) async throws {
        try A11yTree.enable(self)
        let setup = Setup(profile: guideVisible ? "me_member" : "me_no_sum",
                          canvas: .init(width: width, height: size.isAccessibilitySize ? 2600 : 1400, size: size),
                          hidden: guideVisible, guide: guideVisible)
        let (host, _) = try await open(setup, waitFor: "me.grid.more")
        defer { assertReadOnly(host, guest: false) }
        let window = try XCTUnwrap(host.window)
        if size.isAccessibilitySize {
            let name = try record("me.nickname")
            XCTAssertGreaterThan(name.fontSize, name.baseFontSize * 1.3)
        }
        let tag = "me-w\(Int(width))-" + (size.isAccessibilitySize ? "AX3" : "standard")
        if !guideVisible {
            try assertMember(window, hidden: false, guideVisible: false, tag: tag + "-visible")
            // 只改本次夹具独享的金额偏好，不触发复制、跳转、登录或资金动作。
            host.fixture.me.mask.set(true)
            _ = try await frame { current in
                current.probes["me.hero.amount"]?.text == MeView.mask
                    && current.probes["me.estimate.value"]?.text == MeView.mask
            }
            XCTAssertTrue(host.window === window)
        }
        XCTAssertTrue(host.fixture.me.mask.hidden)
        XCTAssertEqual(try text("me.hero.amount"), MeView.mask)
        XCTAssertEqual(try text("me.estimate.value"), MeView.mask)
        try assertMember(window, hidden: true, guideVisible: guideVisible,
                         tag: tag + (guideVisible ? "-guide-hidden" : "-hidden"))
    }

    private func assertMember(_ window: UIWindow, hidden: Bool, guideVisible: Bool, tag: String) throws {
        let all = capture(window, tag: tag)
        let eye = hidden ? "显示金额" : "隐藏金额"
        let amount = hidden ? "金额已隐藏" : CouliFormat.moneySpoken(fen: 1234)
        let estimate = hidden ? "金额已隐藏" : CouliFormat.moneySpoken(fen: 5678)
        let balance = ["可提现余额，" + amount, eye, "钱包", "提现", "预估收益，" + estimate]
        let intro = memberBar + (guideVisible ? guide : [])
        let expected = intro + identity + balance + grid
        assertOrder(expected, in: all, scope: tag)
        assertRoles(all, buttons: ["消息中心", "设置", "复制我的邀请码", eye, "钱包", "提现"])
        assertMoney(all, hidden: hidden)
        XCTAssertFalse(all.contains { $0.label == "去开启" || $0.label.contains("找回订单") })
        XCTAssertFalse(all.contains { $0.label == "我的邀请码" || $0.label == "K7M3QX" })
        let page = try group("me.page", in: window)
        assertOrder(expected, in: page, scope: "me.page")
        try assertGroup("me.identity", identity, in: window)
        try assertGroup("me.balance", balance, in: window)
        if guideVisible {
            try assertGroup("me.guideBar", guide, in: window)
        } else {
            XCTAssertFalse(all.contains { self.guide.contains($0.label) })
        }
    }

    private func guest(width: CGFloat, size: DynamicTypeSize) async throws {
        try A11yTree.enable(self)
        let setup = Setup(profile: nil, canvas: .init(width: width, height: 1400, size: size), guest: true, phase: nil)
        let (host, _) = try await open(setup, waitFor: "me.guest.login")
        defer { assertReadOnly(host, guest: true) }
        if size.isAccessibilitySize {
            let title = try record("me.guest.title")
            XCTAssertGreaterThan(title.fontSize, title.baseFontSize * 1.3)
        }
        let window = try XCTUnwrap(host.window)
        let all = capture(window, tag: "me-guest-w\(Int(width))-" + (size.isAccessibilitySize ? "AX3" : "standard"))
        let expected = ["我的", "设置"] + guestCard + ["更多服务", "帮助中心"]
        assertOrder(expected, in: all, scope: "游客窗口")
        assertRoles(all, buttons: ["设置", "登录 / 注册", "帮助中心"])
        let page = try group("me.guestPage", in: window)
        assertOrder(expected, in: page, scope: "me.guestPage")
        try assertGroup("me.guest", guestCard, in: window)
        let forbidden = ["消息中心", "邀请码", "邀请人", "可提现余额", "预估收益", "钱包", "隐藏金额", "显示金额", "金额已隐藏"]
        for field in all.flatMap(\.fields) {
            XCTAssertFalse(forbidden.contains { field.contains($0) } || field == "提现" || hasAmount(field), field)
        }
    }

    private func assertReadOnly(_ host: MeVisualHost, guest: Bool) {
        XCTAssertEqual(meReads, guest ? 0 : 1)
        XCTAssertTrue(WalletStubProtocol.requests.allSatisfy { $0.method == "GET" })
        XCTAssertTrue(host.fixture.router.path.isEmpty)
        XCTAssertEqual(host.fixture.clipboard.changeCount, 0)
        XCTAssertNil(host.fixture.clipboard.last)
        XCTAssertEqual(host.fixture.system.permissionRequests, 0)
    }

    /// 只过滤与本组无关的项。没有用 Set 去重或按预期次序取首个匹配，重复项和跨组抢先都会使断言失败。
    private func assertOrder(_ expected: [String], in stops: [Stop], scope: String) {
        let labels = stops.map(\.label)
        XCTAssertEqual(labels.filter { expected.contains($0) }, expected, "\(scope) 原始停靠顺序 \(labels)")
    }

    private func assertRoles(_ stops: [Stop], buttons: [String]) {
        let titles = stops.filter { $0.label == "我的" && $0.traits.contains(.header) }
        XCTAssertEqual(titles.count, 1, "页名应保留标题语义")
        for title in buttons {
            let matches = stops.filter { $0.label == title && $0.traits.contains(.button) }
            XCTAssertEqual(matches.count, 1, "\(title) 应独立聚焦为按钮")
        }
    }

    private func assertMoney(_ stops: [Stop], hidden: Bool) {
        for title in ["可提现余额", "预估收益"] {
            XCTAssertEqual(stops.filter { $0.label.hasPrefix(title) }.count, 1, "\(title) 不拆开重复朗读")
        }
        XCTAssertFalse(stops.contains { $0.label == (hidden ? "隐藏金额" : "显示金额") })
        let fields = stops.flatMap(\.fields)
        XCTAssertFalse(fields.contains { $0.contains("99") }, "不得读出 available_fen")
        if hidden {
            for field in fields {
                XCTAssertFalse(hasAmount(field), "隐藏后的名称、值、提示或操作名泄露了金额 \(field)")
            }
        } else {
            for fen: Int64 in [1234, 5678] {
                let amount = CouliFormat.moneySpoken(fen: fen)
                XCTAssertEqual(fields.filter { $0.contains(amount) }.count, 1, "\(amount) 只能播报一次")
            }
            XCTAssertFalse(fields.contains { $0.contains("金额已隐藏") })
        }
    }

    private func hasAmount(_ field: String) -> Bool {
        let numbers = field.filter(\.isNumber)
        return ["1234", "5678", "99"].contains { numbers.contains($0) }
            || ["¥", "￥", "****"].contains { field.contains($0) }
    }

    private func group(_ id: String, in window: UIWindow) throws -> [Stop] {
        let container = try XCTUnwrap(A11yTree.node(id, in: window), "缺少可访问性容器 \(id)")
        XCTAssertFalse(container.isElement, "\(id) 不应把内部操作合并为一个停靠点")
        return A11yTree.stops(container.object).map { Stop($0) }
    }

    private func assertGroup(_ id: String, _ expected: [String], in window: UIWindow) throws {
        let children = try group(id, in: window)
        XCTAssertEqual(children.map(\.label).filter { !$0.isEmpty }, expected, "\(id) 内的停靠点缺失、重复或错序")
    }

    private func capture(_ window: UIWindow, tag: String) -> [Stop] {
        let stops = A11yTree.stops(window).map { Stop($0) }
        let lines = stops.enumerated().map { index, stop in
            "\(index) \(stop.fields) traits=\(stop.traits.rawValue) frame=\(stop.frame)"
        }
        let attachment = XCTAttachment(string: (["UIKit 容器公开的停靠点，页面实际遍历顺序"] + lines).joined(separator: "\n"))
        attachment.name = tag + "-app-stops"
        attachment.lifetime = .keepAlways
        add(attachment)
        XCTAssertFalse(stops.isEmpty)
        return stops
    }

    private struct Stop {
        let label: String
        let fields: [String]
        let traits: UIAccessibilityTraits
        let frame: CGRect

        @MainActor
        init(_ element: NSObject) {
            label = element.accessibilityLabel ?? ""
            let actions = element.accessibilityCustomActions?.map(\.name) ?? []
            fields = [label, element.accessibilityValue ?? "", element.accessibilityHint ?? ""] + actions
            traits = element.accessibilityTraits
            frame = element.accessibilityFrame
        }
    }
}
