@testable import Couli
import CouliNetwork
import Foundation
import Generated
import Purchase
import Router
import Trade
import UIKit
import XCTest

/// 真正的分享生成、AuthManage 路由和授权执行器。测试手动连接分享页的两次生命周期回调，
/// 不修改未发布的 ProductShare 入口。系统授权窗口和网络应答由已有夹具截获。
@MainActor
final class ShareAuthorizationReturnGuardTests: XCTestCase {
    private typealias Stub = AuthConfirmationStub
    private typealias Network = WalletStubProtocol

    private func startShare() async throws -> ShareRoundTrip {
        let flow = try ShareRoundTrip()
        addTeardownBlock { @MainActor in
            flow.share.leave()
            await flow.scene.finish()
        }
        try await flow.requireAuthorization()
        return flow
    }

    func testConsecutiveListPublicationsKeepLaunchAliveAndGenerateOnceAfterVerifiedBinding() async throws {
        let flow = try await startShare()
        let list = try await flow.bindAndHoldRefresh()
        Network.release(list, with: Stub.rows("active"))
        try await flow.expectGeneration(reads: 2)
    }

    func testFailedVerificationCanReadAgainWithoutReauthorizingAndGenerateOnce() async throws {
        let flow = try await startShare()
        let list = try await flow.bindAndHoldRefresh()
        Network.release(list, with: .envelope(code: 50001, data: "{}", headers: [:]))
        let previous = try await flow.expectNoGeneration(recheck: true)
        let next = try flow.open(rechecking: previous)
        XCTAssertNotEqual(next.management, previous.management)
        let retry = try await Stub.held(Stub.list, number: 3)
        flow.scene.assertNoReplay()
        XCTAssertTrue(next.confirming)
        Network.release(retry, with: Stub.rows("active"))
        try await flow.expectGeneration(reads: 3)
    }

    func testAlreadyActiveOnInitialReadIsNotProofOfANewBinding() async throws {
        let flow = try await startShare()
        _ = try flow.open()
        let list = try await Stub.held(Stub.list, number: 1)
        Network.release(list, with: Stub.rows("active"))
        _ = try await flow.expectNoGeneration(recheck: false)
        flow.scene.assertNoReplay(attempts: 0)
        XCTAssertEqual(Stub.count(Stub.list), 1)
    }

    func testSuccessfulBindWithInvalidFinalRowDoesNotGenerate() async throws {
        let flow = try await startShare()
        let list = try await flow.bindAndHoldRefresh()
        Network.release(list, with: Stub.rows("invalid"))
        _ = try await flow.expectNoGeneration(recheck: false)
        flow.scene.assertNoReplay()
        XCTAssertEqual(Stub.count(Stub.list), 2)
    }
}

@MainActor
private final class ShareRoundTrip {
    typealias Stub = AuthConfirmationStub
    typealias Network = WalletStubProtocol
    private static let shares = "/v1/shares"
    let scene: AuthConfirmationScene
    let share: ShareController
    private let origin = RouteDestination(
        route: AppShare.route, params: ["platform": .string("taobao"), "product_key": .string("tb:milk")]
    )
    private var current: ShareAuthorizationReturn?
    private var config: AuthManagePageConfig?

    init() throws {
        scene = try AuthConfirmationScene()
        let network = scene.rig.fixture.network
        let bytes = ProductVisualImages.stripes()
        share = ShareController(
            request: .init(platform: "taobao", productKey: "tb:milk", itemRef: "ref-tb:milk"),
            api: network.client, images: ShareImageStore(fetch: { _ in bytes }, decode: { UIImage(data: $0) }),
            ownershipNow: { network.ownershipNow() }
        )
        scene.rig.router.path = [origin]
        let paths = [Self.shares, Stub.url, Stub.bind, Stub.list]
        Network.install { paths.contains($0.path) ? .hold : Stub.success("{}") }
    }

    func requireAuthorization() async throws {
        share.start()
        let creation = try await heldShare(1)
        let data = #"{"auth_url":"https://oauth.example.invalid/authorize","state":"S0","auth_methods":["web_code"]}"#
        Network.release(creation.id, with: .envelope(code: 30101, data: data, headers: [:]))
        await authResetWait { self.share.phase != .generating }
        XCTAssertTrue(share.acceptsAuthorization(30101))
    }

    func open(rechecking previous: ShareAuthorizationReturn? = nil) throws -> ShareAuthorizationReturn {
        let router = scene.rig.router
        let network = scene.rig.fixture.network
        XCTAssertEqual(router.path.last?.id, origin.id)
        let destination = try scene.rig.openManageRoute()
        let page = scene.rig.trade.authManagePage(destination, webCode: scene.web.authorizer)
        let owner = network.ownershipNow()
        let pending = ShareAuthorizationReturn(
            origin: origin.id, management: destination.id, platform: "taobao", code: 30101,
            owner: owner, rechecking: previous
        ) { [origin, share] in
            router.path.last?.id == destination.id && router.path.dropLast().last?.id == origin.id
                && network.ownershipNow() == owner && share.acceptsAuthorization(30101)
        }
        config = page
        current = pending
        pending.start(page)
        pending.start(page)
        return pending
    }

    func bindAndHoldRefresh() async throws -> Int {
        let pending = try open()
        let page = try XCTUnwrap(config)
        let first = try await Stub.held(Stub.list, number: 1)
        Network.release(first, with: Stub.rows("unbound"))
        // load() 连续发布 rows、phase、errorKey 等。后一次空闲状态不能结束尚排在主线程的启动。
        await authResetWait { pending.ended || self.held(Stub.url, number: 1) != nil }
        XCTAssertFalse(pending.ended, "列表更新不能提前结束本次授权")
        let url = try XCTUnwrap(held(Stub.url, number: 1), "应进入真实取授权地址阶段")
        XCTAssertEqual(scene.rig.router.path.last?.id, pending.management)
        XCTAssertEqual(page.controller.state.busyPlatform, "taobao")
        let start = try await scene.startWeb(url.id)
        let bind = try await scene.submit(start)
        XCTAssertTrue(pending.confirming)
        XCTAssertNil(pending.confirmed)
        Network.release(bind, with: Stub.bound)
        let refresh = try await Stub.held(Stub.list, number: 2)
        XCTAssertEqual(scene.rig.router.path.last?.id, pending.management)
        XCTAssertTrue(pending.confirming)
        XCTAssertNil(pending.confirmed, "POST 成功后须等绑定列表回查")
        XCTAssertEqual(Stub.count(Self.shares), 1)
        return refresh
    }

    func expectNoGeneration(recheck: Bool) async throws -> ShareAuthorizationReturn {
        let result = try await returned()
        XCTAssertNil(result.confirmed)
        XCTAssertEqual(result.needsVerification, recheck)
        XCTAssertTrue(share.acceptsAuthorization(30101))
        XCTAssertNil(share.materials)
        XCTAssertEqual(Stub.count(Self.shares), 1)
        return result
    }

    func expectGeneration(reads: Int) async throws {
        let result = try await returned()
        let row = try XCTUnwrap(result.confirmed)
        XCTAssertTrue(row.authorized)
        XCTAssertEqual(row.platform, "taobao")
        XCTAssertFalse(result.needsVerification)
        let second = try await heldShare(2)
        let first = try XCTUnwrap(Network.requests("POST", Self.shares).first)
        let originalKey = try XCTUnwrap(first.header("Idempotency-Key"))
        let newKey = try XCTUnwrap(second.header("Idempotency-Key"))
        XCTAssertFalse(newKey.isEmpty)
        XCTAssertNotEqual(originalKey, newKey, "不能重放已结算为 30101 的请求")
        XCTAssertEqual(second.json["product_key"] as? String, "tb:milk")
        Network.release(second.id, with: Stub.success(DebugFakeShare.materials(1)))
        await authResetWait { self.share.phase != .generating }
        XCTAssertEqual(share.phase, .ready)
        XCTAssertNotNil(share.materials)
        share.resumeAfterAuthorization(result.code, confirmed: row)
        await authResetDrain()
        XCTAssertEqual(Stub.count(Self.shares), 2, "首次 30101 加一次成功生成")
        XCTAssertEqual(Stub.count(Stub.list), reads)
        scene.assertNoReplay()
    }

    private func returned() async throws -> ShareAuthorizationReturn {
        let result = try XCTUnwrap(current)
        await authResetWait { self.scene.rig.router.path.last?.id == self.origin.id }
        XCTAssertEqual(scene.rig.router.path.last?.id, origin.id)
        XCTAssertTrue(result.ended)
        if let row = result.confirmed {
            share.resumeAfterAuthorization(result.code, confirmed: row)
            share.resumeAfterAuthorization(result.code, confirmed: row)
        }
        return result
    }

    private func heldShare(_ number: Int) async throws -> Network.Recorded {
        await authResetWait { self.held(Self.shares, number: number) != nil }
        let request = try XCTUnwrap(held(Self.shares, number: number))
        XCTAssertEqual(request.method, "POST")
        return request
    }

    private func held(_ path: String, number: Int) -> Network.Recorded? {
        let item = Network.requests.filter { $0.path == path }.dropFirst(number - 1).first
        guard let item, Network.heldIds.contains(item.id) else { return nil }
        return item
    }
}
