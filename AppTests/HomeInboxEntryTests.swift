@testable import Couli
import CouliNetwork
import Foundation
import Router
import SwiftUI
import UIKit
import XCTest

/// R4 首页消息铃（home.messages）的行为验收：完整 RootView + 真实 Router / 守卫 / ApiClient，传输层是本地 WalletStubProtocol。
/// - 游客、会员同一个入口；问 AI 不在首页吸顶栏；入口不可用时什么都不画；
/// - 只有已同意、身份可读、作用域 full 的会员才发 getUnreadMessageCount；未读 > 0 才有红点（按 badge.background 令牌数像素）；
/// - 失败、退出、换账号后不留旧红点。
@MainActor
final class HomeInboxEntryTests: HomeAppTestCase {
    private static let bell = "home.messages"
    private static let unreadPath = "/v1/messages/unread-count"
    private static let unreadKey = "GET " + unreadPath
    private var window: UIWindow?

    override func setUp() async throws {
        try await super.setUp()
        UserDefaultsPendingBackend().delete()
        AppColorBlockImages.install()
        try A11yTree.enable(self)
    }

    override func tearDown() async throws {
        close()
        AppColorBlockImages.uninstall()
        UserDefaultsPendingBackend().delete()
        try? FileManager.default.removeItem(at: MeAppFixture.localDirectory(suiteName))
        try await super.tearDown()
    }

    // MARK: - 入口

    func testGuestBellGoesThroughMessagesLoginGuardWithoutFetching() async throws {
        answerUnread(5)
        let fixture = make(account: nil)
        let canvas = try await mount(fixture)
        let bell = try bellNode(in: canvas)
        XCTAssertNil(A11yTree.node("home.askAI", in: canvas), "首页吸顶栏不放问 AI")
        XCTAssertNotNil(A11yTree.node("home.lookup", in: canvas), "保留【查返利】")
        await quietWindow(0.5)
        XCTAssertTrue(unreadRequests.isEmpty, "游客不取未读数")
        XCTAssertEqual(badgePixels(in: canvas), 0)

        XCTAssertTrue(A11yTree.activate(bell))
        await waitUntil("游客点消息铃应到登录页") { fixture.router.path.last?.route == RoutePolicy.login }
        XCTAssertEqual(fixture.router.path.map(\.route), [RoutePolicy.login], "登录前不得先压入消息页")
        let pending = try XCTUnwrap(UserDefaultsPendingBackend().read(), "守卫应登记登录后的去向")
        XCTAssertTrue(pending.contains(RoutePolicy.messages), "登录后的去向是消息页：\(pending)")
    }

    func testMemberBellOpensMessages() async throws {
        answerUnread(0)
        let fixture = make()
        let canvas = try await mount(fixture)
        XCTAssertNil(A11yTree.node("home.askAI", in: canvas), "首页吸顶栏不放问 AI")
        let bell = try bellNode(in: canvas)
        XCTAssertTrue(A11yTree.activate(bell))
        // 同一主线程片段里读完就清栈、拆窗口：消息页是 H5，不能让它渲染出来加载真实网页
        let opened = fixture.router.path.map(\.route)
        fixture.router.path = []
        close()
        XCTAssertEqual(opened, [RoutePolicy.messages])
    }

    /// 路由未知或未开放时外壳传 `messages: false`：不画消息铃，也不退回问 AI；搜索与【查返利】照常。
    func testUnavailableMessagesRouteHidesBellInsteadOfFallingBackToAgent() async {
        let fixture = MeAppFixture.make(suiteName: suiteName, defaults: defaults)
        let row = HomeSearchRow(onSearch: {}, messages: false, onMessages: {}, inbox: HomeInboxUnread(),
                                onLookup: {}, lookupEnabled: true)
            .environmentObject(fixture.me)
        let canvas = show(AnyView(row))
        await waitUntil("搜索行没有画出来") { A11yTree.node("home.search", in: canvas) != nil }
        XCTAssertNotNil(A11yTree.node("home.lookup", in: canvas))
        XCTAssertNil(A11yTree.node(Self.bell, in: canvas))
        XCTAssertNil(A11yTree.node("home.askAI", in: canvas))
    }

    func testSearchSpokenNameIsFullAtEveryWidthAndSize() async {
        let fixture = MeAppFixture.make(suiteName: suiteName, defaults: defaults)
        for width in [320, 390] as [CGFloat] {
            for size in [DynamicTypeSize.large, .xxLarge, .accessibility5] {
                let row = HomeSearchRow(
                    onSearch: {}, messages: true, onMessages: {}, inbox: HomeInboxUnread(),
                    onLookup: {}, lookupEnabled: true
                ).environmentObject(fixture.me).environment(\.dynamicTypeSize, size)
                let canvas = show(AnyView(row), width: width)
                await waitUntil("搜索行没有画出来") { A11yTree.node("home.search", in: canvas) != nil }
                let name = "\(Int(width))/\(size)"
                XCTAssertEqual(A11yTree.node("home.search", in: canvas)?.label, "搜商品名或粘贴链接", name)
                XCTAssertEqual(A11yTree.node("home.lookup", in: canvas)?.label, "查返利", name)
                XCTAssertNotNil(A11yTree.node(Self.bell, in: canvas), name)
                close()
            }
        }
    }

    // MARK: - 未读数与红点

    func testFullMemberFetchesUnreadAndShowsBadge() async throws {
        answerUnread(3)
        let canvas = try await mount(make())
        await waitUntil("完整会员应取未读数") { !self.unreadRequests.isEmpty }
        XCTAssertEqual(unreadRequests.first?.header("Authorization"), "Bearer at-user-a")
        await waitForBadge(in: canvas)
    }

    func testZeroUnreadShowsBellWithoutBadge() async throws {
        answerUnread(0)
        try await assertFetchedWithoutBadge()
    }

    func testFailedUnreadRequestKeepsBellWithoutBadge() async throws {
        script.on(Self.unreadKey, .disconnect)
        try await assertFetchedWithoutBadge()
    }

    func testRestrictedSessionDoesNotFetchUnread() async throws {
        answerUnread(5)
        let fixture = make(account: nil)
        try fixture.tokens.save(access: "at-user-a", refresh: "rt-user-a", scope: "deletion_only", account: "user-a")
        XCTAssertEqual(fixture.client.isolatedSessionScope, "deletion_only", "前提：受限会话")
        let canvas = try await mount(fixture)
        await quietWindow(0.5)
        XCTAssertTrue(unreadRequests.isEmpty, "受限会话不取未读数")
        XCTAssertNil(A11yTree.node("home.askAI", in: canvas))
    }

    func testBasicModeDoesNotFetchUnread() async throws {
        answerUnread(5)
        let canvas = try await mount(make(decision: "basic_mode"))
        await quietWindow(0.5)
        XCTAssertTrue(unreadRequests.isEmpty, "没有同意时不取未读数")
        XCTAssertNil(A11yTree.node("home.askAI", in: canvas))
    }

    func testUnreadableIdentityWaitsUntilConfirmed() async throws {
        answerUnread(3)
        let fixture = make()
        let canvas = try await mount(fixture) { fixture.store.failReads(fromNth: 1) }
        await quietWindow(0.5)
        XCTAssertTrue(unreadRequests.isEmpty, "身份读不出时不取未读数")
        fixture.store.stopFailing()
        fixture.routing.sessionStateChanged(resumePending: false)
        await waitUntil("身份确认后应取未读数") { !self.unreadRequests.isEmpty }
        await waitForBadge(in: canvas)
    }

    // MARK: - 会话变化

    func testSigningOutClearsBadgeButKeepsBell() async throws {
        answerUnread(3)
        let fixture = make()
        let canvas = try await mount(fixture)
        await waitForBadge(in: canvas)
        fixture.endSession()
        await fixture.waitForController(account: nil, level: .guest)
        await waitUntil("退出后红点应消失") { self.badgePixels(in: canvas) == 0 }
        _ = try bellNode(in: canvas)
    }

    func testLateUnreadOfPreviousAccountDoesNotMarkNewAccount() async throws {
        script.on(Self.unreadKey, .hold)
        let fixture = make()
        let canvas = try await mount(fixture)
        await waitUntil("A 的未读请求应在途") { !WalletStubProtocol.heldIds.isEmpty }
        let held = WalletStubProtocol.heldIds
        answerUnread(0)
        try fixture.switchAccount(to: "user-b")
        await fixture.waitForController(account: "user-b", level: .member)
        await waitUntil("换账号后应按 B 重新取") {
            self.unreadRequests.contains { $0.header("Authorization") == "Bearer at-user-b" }
        }
        held.forEach { WalletStubProtocol.release($0, with: Self.unread(5)) }
        await quietWindow(0.5)
        XCTAssertEqual(badgePixels(in: canvas), 0, "A 迟到的未读数不得标在 B 上")
    }

    // MARK: - 工具

    private var unreadRequests: [WalletStubProtocol.Recorded] {
        requests("GET", Self.unreadPath)
    }

    private static func unread(_ count: Int) -> WalletStubProtocol.Reply {
        .envelope(code: 0, data: "{\"unread_count\":\(count)}", headers: [:])
    }

    private func answerUnread(_ count: Int) {
        script.on(Self.unreadKey, Self.unread(count))
    }

    private func assertFetchedWithoutBadge(file: StaticString = #filePath, line: UInt = #line) async throws {
        let canvas = try await mount(make())
        await waitUntil("完整会员应取未读数", file: file, line: line) { !self.unreadRequests.isEmpty }
        await quietWindow(0.5)
        XCTAssertEqual(badgePixels(in: canvas), 0, "没有未读不得画红点", file: file, line: line)
    }

    private func bellNode(in canvas: UIWindow, file: StaticString = #filePath, line: UInt = #line) throws -> A11yNode {
        let node = try XCTUnwrap(A11yTree.node(Self.bell, in: canvas), "缺消息铃", file: file, line: line)
        XCTAssertTrue(node.label.contains("消息"), "读屏名：\(node.label)", file: file, line: line)
        XCTAssertGreaterThanOrEqual(node.frame.width, 44 - 0.01, file: file, line: line)
        XCTAssertGreaterThanOrEqual(node.frame.height, 44 - 0.01, file: file, line: line)
        return node
    }

    /// 消息铃范围内红点令牌色的像素数（1 倍图）；没有铃时为 nil（轮询用，不在这里记失败）。铃本身是 text.primary，不会算进来。
    private func badgePixels(in canvas: UIWindow) -> Int? {
        guard let color = ShellTabBarProbe.token("badge.background"),
              let frame = A11yTree.node(Self.bell, in: canvas)?.frame else { return nil }
        return ShellTabBarProbe.count(ShellTabBarProbe.render(canvas), in: frame, near: color, tolerance: 24)
    }

    private func waitForBadge(in canvas: UIWindow, file: StaticString = #filePath, line: UInt = #line) async {
        await waitUntil("有未读时消息铃应有红点", file: file, line: line) {
            (self.badgePixels(in: canvas) ?? 0) >= 8
        }
    }

    /// `beforeRoot` 在首页启动之后、外壳组装之前执行。
    private func mount(_ fixture: HomeAppFixture, beforeRoot: () -> Void = {}) async throws -> UIWindow {
        await fixture.launch()
        beforeRoot()
        let canvas = show(HomeVisualAppHost.root(fixture, defaults: defaults, directory: storageRoot))
        await settle(40)
        await fixture.controller.whenIdle()
        await settle()
        return canvas
    }

    private func show(_ root: AnyView, width: CGFloat = 390) -> UIWindow {
        close()
        let scene = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first
        let canvas = scene.map { UIWindow(windowScene: $0) } ?? UIWindow(frame: .zero)
        canvas.frame = CGRect(x: 0, y: 0, width: width, height: 844)
        canvas.overrideUserInterfaceStyle = .light
        canvas.rootViewController = UIHostingController(rootView: root)
        canvas.makeKeyAndVisible()
        canvas.layoutIfNeeded()
        window = canvas
        return canvas
    }

    private func close() {
        window?.isHidden = true
        window?.rootViewController = nil
        window = nil
    }
}
