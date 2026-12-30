import Combine
@testable import Couli
import DesignSystem
import Foundation
import Product
import SwiftUI
import Trade
import XCTest

// ShareBackgroundRefusalGuardTests 的步骤与核对。

/// 拒绝到达与切后台的先后。
enum RefusalArrival {
    case inBackground
    /// 拒绝已写入授权页，同一轮主线程里紧接着切后台。
    case justBeforeBackground
}

enum ManualExit {
    case cancel
    case systemBack
}

extension WalletStubProtocol.Reply {
    static var bound: Self {
        AuthConfirmationStub.bound
    }

    static var conflict: Self {
        .envelope(code: 30151, data: "{}", headers: [:])
    }

    static var expired: Self {
        .envelope(code: 30104, data: #"{"reason":"credential_invalid"}"#, headers: [:])
    }

    static var blocked: Self {
        .envelope(code: 30153, data: "{}", headers: [:])
    }

    static var lost: Self {
        .disconnect
    }

    static var broken: Self {
        .envelope(code: 50001, data: "{}", headers: [:])
    }

    static func unavailable(_ code: Int) -> Self {
        .envelope(code: code, data: #"{"reason":"auth_unavailable"}"#, headers: [:])
    }
}

@MainActor
extension MeTestCase {
    /// 淘宝商品的分享页已被授权码拦下，等用户点【去授权】。
    func startTaobaoShare() async throws -> ShareSystemBackFlow {
        let fixture = make()
        _ = await loadedTab(fixture)
        XCTAssertTrue(fixture.me.canPromote)
        let flow = try ShareSystemBackFlow(fixture, platform: "taobao")
        addTeardownBlock { @MainActor in
            flow.finish()
            await settle()
        }
        try await flow.requireAuthorization(config: MeSamples.config)
        return flow
    }
}

@MainActor
extension ShareSystemBackFlow {
    /// 绑定返回 30104，正在重新取授权地址。
    func holdRecoveryURL() async throws -> Int {
        let bind = try await holdBinding()
        Network.release(bind, with: .envelope(code: 30104, data: "{}", headers: [:]))
        let url = try await Stub.held(Stub.url, number: 2)
        XCTAssertEqual(manage?.controller.state.stage, .requestingAddress)
        XCTAssertEqual(action?.ended, false, "前提是仍属本次授权")
        return url
    }

    func release(_ request: Int, _ reply: Network.Reply) async throws {
        let controller = try XCTUnwrap(manage).controller
        XCTAssertEqual(controller.state.busyPlatform, platform, "前提是请求仍在途")
        Network.release(request, with: reply)
        await authResetWait { controller.state.busyPlatform == nil }
        await authResetDrain()
        XCTAssertNil(controller.state.busyPlatform, "前提是结果已到达")
        XCTAssertFalse(controller.canPresentResult, "前提是 App 在后台")
    }

    /// 收到结果并回到前台。全程停在授权页，不返回、不生成、不查询。
    func receiveRefusal(_ request: Int, _ reply: Network.Reply, _ arrival: RefusalArrival) async throws {
        let controller = try XCTUnwrap(manage).controller
        let lists = Stub.count(Stub.list)
        var watch: AnyCancellable?
        switch arrival {
        case .inBackground:
            sceneChanged(active: false)
        case .justBeforeBackground:
            watch = controller.$state.dropFirst().first { $0.refusal != nil }.sink { [weak self] _ in
                MainActor.assumeIsolated { self?.sceneChanged(active: false) }
            }
        }
        try await release(request, reply)
        watch?.cancel()
        try expectWaiting("后台")
        sceneChanged(active: true)
        await authResetDrain()
        XCTAssertTrue(controller.canPresentResult, "前提是已回到前台")
        try expectWaiting("回到前台")
        XCTAssertEqual(Stub.count(Stub.list), lists, "明确拒绝或断线后不能自动再查")
    }

    func expectWaiting(_ place: String) throws {
        let management = try XCTUnwrap(action).management
        XCTAssertEqual(router.path.last?.id, management, "\(place)不能自动返回分享页")
        XCTAssertEqual(Stub.count(Self.shares), 1, "\(place)不能自动生成")
        XCTAssertNil(page.controller.materials, place)
        XCTAssertNil(page.toast, "\(place)时用户还没回到分享页")
        XCTAssertEqual(page.controller.phase, .failed(.authRequired(code: code)), place)
    }

    func leave(_ exit: ManualExit) async throws {
        switch exit {
        case .cancel:
            try XCTUnwrap(action).cancel(XCTUnwrap(manage))
            await waitReturn()
        case .systemBack:
            try systemBack()
        }
    }

    func expectConflictToast() throws {
        try expectWarning("error.30151.auth_manage")
    }

    func expectWarning(_ key: String) throws {
        let reason = AppShareTexts().text(key)
        XCTAssertFalse(reason.isEmpty)
        let toast = try XCTUnwrap(page.toast, "回到原分享页必须说明原因")
        XCTAssertEqual(toast.text, reason)
        XCTAssertEqual(toast.icon, .warning, "失败不能配成功图标")
        XCTAssertFalse(toast.silent, "读屏也要播报")
    }

    /// 提示收起后，再次出现或前后台切换都不能重复提示。
    func expectToastIsNotRepeated() throws {
        let shown = try XCTUnwrap(page.toast)
        page.onReturn()
        XCTAssertEqual(page.toast?.id, shown.id, "同一次结果只提示一次")
        page.toast = nil
        toggleScene()
        page.onReturn()
        XCTAssertNil(page.toast, "收起后不能再提示")
    }

    func expectNoConflictText() {
        let reason = AppShareTexts().text("error.30151.auth_manage")
        XCTAssertFalse(reason.isEmpty)
        XCTAssertNotEqual(page.toast?.text, reason, "没有收到冲突就不能说冲突")
    }

    func expectButtons(shown id: String, message key: String) async {
        let canvas = A11yCanvas(AnyView(NavigationStack { ProductShareScreen(config: page) }), width: 320)
        defer { canvas.close() }
        let shown = await canvas.wait { $0.contains { $0.id == id } }
        XCTAssertTrue(shown, id)
        XCTAssertNil(A11yTree.node("share.authorize", in: canvas.root), "不能再给去授权")
        let texts = AppShareTexts()
        let message = texts.text(key)
        XCTAssertFalse(message.isEmpty)
        let nodes = A11yTree.nodes(canvas.root)
        XCTAssertTrue(nodes.contains { $0.label.contains(message) }, "要说明原因")
        XCTAssertFalse(nodes.contains { $0.isButton && $0.label == texts.text(ProductShareKeys.retry) })
    }

    /// 旧回调和重试都不能再打开授权，也不能重新生成。
    func expectClosedToAuthorization() async {
        let lists = Stub.count(Stub.list)
        XCTAssertFalse(page.controller.acceptsAuthorization(code))
        page.onReturn()
        page.onAuthorize(code)
        page.controller.retry()
        await authResetDrain()
        XCTAssertEqual(router.path.last?.id, origin.id, "不能再打开授权")
        XCTAssertEqual(Stub.count(Self.shares), 1)
        XCTAssertEqual(Stub.count(Stub.list), lists)
        XCTAssertNil(page.controller.materials)
    }
}
