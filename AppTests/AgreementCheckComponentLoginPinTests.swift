@testable import Couli
import DesignSystem
import Foundation
import Login
import SwiftUI
import UIKit
import XCTest

/// FU-IOS-AGREEMENT-CHECK-COMPONENT 回归钉（登录协议行）：换组件库勾选圆后，标识、命中区、行为不变。
/// 读屏文案按 R4 原稿更新：勾选框的名称就是整句声明（含自动注册说明），不放在用户可关闭的提示里。
/// 夹具照 A11yLoginTests（MeAppFixture + 本地假服务出生产短信登录页，打开 SwiftUI 无障碍树，按读屏方式双击）。
@MainActor
final class AgreementCheckComponentLoginPinTests: MeTestCase {
    private static let phone = "13800005678"
    private static let statement = "我已阅读并同意《用户协议》和《隐私政策》，未注册的手机号验证后将自动注册凑狸账号"
    private var canvas: A11yCanvas?
    /// 整条用例强持有夹具（AppLogin、页面配置的闭包对它是 unowned / weak 引用），tearDown 再放（同 A11yLoginTests 在用例里持 fixture）。
    private var fixture: MeAppFixture?

    override func setUpWithError() throws {
        try super.setUpWithError()
        script.ok("POST /v1/auth/sms-codes", "{\"resend_after_sec\":60,\"expires_in_sec\":300}")
    }

    override func setUp() async throws {
        try await super.setUp()
        try A11yTree.enable(self)
    }

    override func tearDown() {
        canvas?.close()
        canvas = nil
        fixture = nil
        super.tearDown()
    }

    // MARK: - 操作（同 A11yLoginTests）

    private func mount() async -> A11yCanvas {
        let fixture = make(account: nil)
        self.fixture = fixture
        let canvas = A11yCanvas(AnyView(LoginView(config: fixture.login.pageConfig(restricted: false))))
        self.canvas = canvas
        await canvas.pump(0.8)
        return canvas
    }

    private func typePhone(in canvas: A11yCanvas, file: StaticString = #filePath, line: UInt = #line) async throws {
        func fields(_ view: UIView) -> [UITextField] {
            ((view as? UITextField).map { [$0] } ?? []) + view.subviews.flatMap(fields)
        }
        let field = try XCTUnwrap(fields(canvas.window).first { $0.keyboardType == .phonePad },
                                  "没有手机号输入框", file: file, line: line)
        _ = field.becomeFirstResponder()
        field.insertText(Self.phone)
        await canvas.pump(0.3)
        canvas.window.endEditing(true)
        await canvas.pump(0.3)
    }

    private func activate(_ id: String, in canvas: A11yCanvas, file: StaticString = #filePath,
                          line: UInt = #line) async throws {
        let enabled = await canvas.wait(3) { nodes in
            nodes.contains { $0.id == id && $0.isElement && !$0.traits.contains(.notEnabled) }
        }
        XCTAssertTrue(enabled, "\(id) 不在树里或不可用\n\(A11yTree.dump(A11yTree.elements(canvas.root)))",
                      file: file, line: line)
        let node = try XCTUnwrap(A11yTree.elements(canvas.root).first { $0.id == id }, file: file, line: line)
        XCTAssertTrue(A11yTree.activate(node), "\(id) 没有接住双击", file: file, line: line)
        await canvas.pump(0.3)
    }

    /// 协议确认框标题：取运行时文案（契约优先、草稿兜底，同页面取法），不写死中文。
    private func confirmTitle(file: StaticString = #filePath, line: UInt = #line) throws -> String {
        let title = try XCTUnwrap(fixture, "前提：已挂页面", file: file, line: line).login.texts
            .text(LoginKeys.confirmTitle)
        XCTAssertFalse(title.isEmpty, "前提：确认框标题文案非空", file: file, line: line)
        return title
    }

    private func checkbox(_ canvas: A11yCanvas, file: StaticString = #filePath, line: UInt = #line) throws -> A11yNode {
        try XCTUnwrap(A11yTree.node("login.agreeCheckbox", in: canvas.root), "协议行标识 login.agreeCheckbox 不变",
                      file: file, line: line)
    }

    private func selected(_ expected: Bool, in canvas: A11yCanvas) async -> Bool {
        await canvas.wait(3) { nodes in
            nodes.contains { $0.id == "login.agreeCheckbox" && $0.traits.contains(.selected) == expected }
        }
    }

    // MARK: - 用例

    /// 协议行：一个读屏项，名称为整句声明、没有提示、按钮、默认未选中、命中区 ≥ 44；
    /// 《用户协议》《隐私政策》仍是两个独立读屏项（标识不变），与协议行命中区不重叠。
    func testAgreementRowSpeaksFullStatementAndKeepsIdentifierAndHitArea() async throws {
        let canvas = await mount()
        let row = try checkbox(canvas)
        XCTAssertTrue(row.isElement, "协议行是一个读屏项")
        XCTAssertEqual(row.label, Self.statement, "关掉读屏提示也要读到整句声明")
        XCTAssertEqual(row.object.accessibilityHint ?? "", "", "名称已读全，不再用提示重复")
        XCTAssertTrue(row.isButton, "读屏为按钮")
        XCTAssertFalse(row.traits.contains(.selected), "默认未选中")
        // 量法与 UITests/LoginSmokeTests.swift checkHitTargetsAndOrder（:108-119）一致：焦点环在框外时读屏框每边比命中区大 4pt
        // （DesignSystem Foundation.swift 焦点环说明），三个框都先 insetBy(4) 去掉外扩，再判宽、高 ≥ 43.5；
        // 流式布局里三者相邻，外扩部分本就相交，只要求去外扩的框（再内缩 0.5）两两不相交。
        let ring: CGFloat = 4
        let agreement = try XCTUnwrap(A11yTree.node("login.link.agreement", in: canvas.root), "协议链接标识不变")
        let privacy = try XCTUnwrap(A11yTree.node("login.link.privacy", in: canvas.root), "隐私链接标识不变")
        for node in [row, agreement, privacy] {
            XCTAssertTrue(node.isElement, "\(node.id) 是独立读屏项")
            let hit = node.frame.insetBy(dx: ring, dy: ring)
            XCTAssertGreaterThanOrEqual(hit.height, 43.5, "\(node.id) 去外扩后命中区高 ≥ 44：\(hit)")
            XCTAssertGreaterThanOrEqual(hit.width, 43.5, "\(node.id) 去外扩后命中区宽 ≥ 44：\(hit)")
        }
        let box = row.frame.insetBy(dx: ring, dy: ring)
        let link = agreement.frame.insetBy(dx: ring, dy: ring)
        let other = privacy.frame.insetBy(dx: ring, dy: ring)
        XCTAssertFalse(box.intersects(link.insetBy(dx: 0.5, dy: 0.5)), "协议行不压《用户协议》：\(box) \(link)")
        XCTAssertFalse(box.intersects(other.insetBy(dx: 0.5, dy: 0.5)), "协议行不压《隐私政策》：\(box) \(other)")
        XCTAssertFalse(link.intersects(other.insetBy(dx: 0.5, dy: 0.5)), "两个链接不重叠：\(link) \(other)")
    }

    /// 未勾点【获取验证码】：仍弹协议确认框（标题取运行时文案 login.agree_confirm.title），不发码。
    func testUncheckedGetCodeStillOpensAgreementConfirm() async throws {
        let canvas = await mount()
        try await typePhone(in: canvas)
        XCTAssertFalse(try checkbox(canvas).traits.contains(.selected), "前提：未勾")
        try await activate("login.getCode", in: canvas)
        let title = try confirmTitle()
        let opened = await canvas.wait(8) { $0.contains { $0.isElement && $0.isHeader && $0.label == title } }
        XCTAssertTrue(opened, "未勾点获取验证码要弹协议确认框\n\(A11yTree.dump(A11yTree.elements(canvas.root)))")
        await quietWindow(0.6)
        XCTAssertEqual(requests("POST", "/v1/auth/sms-codes").count, 0, "确认框打开时不发码")
    }

    /// 读屏双击协议行勾上后点【获取验证码】：不弹确认框，直接发码进验证码步。
    func testCheckedGetCodeSkipsConfirmAndSendsCode() async throws {
        let canvas = await mount()
        try await typePhone(in: canvas)
        try await activate("login.agreeCheckbox", in: canvas)
        let checked = await selected(true, in: canvas)
        XCTAssertTrue(checked, "双击协议行后读屏为已选中")
        try await activate("login.getCode", in: canvas)
        let entered = await canvas.wait(8) { $0.contains { $0.id == "login.code" } }
        XCTAssertTrue(entered, "勾选后发码进验证码步")
        let title = try confirmTitle()
        XCTAssertNil(A11yTree.elements(canvas.root).first { $0.label == title }, "勾选后不弹协议确认框")
        XCTAssertEqual(requests("POST", "/v1/auth/sms-codes").count, 1, "直接发码一次")
    }

    /// 协议行再双击取消勾选；点《用户协议》《隐私政策》链接只打开协议，不改勾选。
    func testToggleBackAndLinksDoNotToggle() async throws {
        let canvas = await mount()
        try await activate("login.agreeCheckbox", in: canvas)
        let checked = await selected(true, in: canvas)
        XCTAssertTrue(checked, "第一次双击勾上")
        XCTAssertEqual(try checkbox(canvas).label, Self.statement, "勾上后名称不变，状态只由已选中表达")
        try await activate("login.agreeCheckbox", in: canvas)
        let unchecked = await selected(false, in: canvas)
        XCTAssertTrue(unchecked, "再双击取消")
        for id in ["login.link.agreement", "login.link.privacy"] {
            try await activate(id, in: canvas)
            await quietWindow(0.4)
            XCTAssertFalse(try checkbox(canvas).traits.contains(.selected), "点 \(id) 不勾选")
        }
    }
}
