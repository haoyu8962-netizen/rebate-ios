@testable import Couli
import Foundation
import MeCore
@testable import Product
import ProductSearch
import Router
import Trade
import Update
import XCTest

/// 与生产的 PurchaseStatusSource 一样只通知“配置已变”，不把受影响的平台直接告诉分享页。
@MainActor
private final class SharePlatformChanges: PurchaseStatusSource {
    private var states = ["taobao": "on", "jd": "on"]
    private var handlers: [UUID: @MainActor () -> Void] = [:]

    func purchaseStatus(platform: String) -> String? {
        states[platform]
    }

    func observePurchaseStatus(_ handler: @escaping @MainActor () -> Void) -> SearchObservation {
        let id = UUID()
        handlers[id] = handler
        return SearchObservation { [weak self] in
            MainActor.assumeIsolated { _ = self?.handlers.removeValue(forKey: id) }
        }
    }

    func set(_ platform: String, _ value: String) {
        states[platform] = value
        for handler in Array(handlers.values) {
            handler()
        }
    }
}

/// F-SHARE-08/10、AC-S1-132。同一分享页、同一份合成物料，资格恢复后只能凭新复制打开微信。
@MainActor
final class ShareCopyAvailabilityTests: MeTestCase {
    private let token = "￥本机口令￥"

    private func mounted(_ source: SharePlatformChanges = SharePlatformChanges()) async throws -> ShareCopyScene {
        let checker = StubUpdateChecker(.success(UpdateFixtures.ok))
        let app = make(update: checker)
        _ = await loadedTab(app)
        XCTAssertTrue(app.me.canPromote)
        let line = "复制 \(token) 打开淘宝"
        let copy: [String: Any] = [
            "default_text": "小样\n\(line)\n以平台为准", "include_default": ["title", "tpwd_line"],
            "parts": ["title": "小样", "tpwd_line": line],
        ]
        script.ok("POST /v1/shares", MeSamples.json([
            "link_id": "local", "share_url": "https://s.example.invalid/local", "tpwd": token, "copy": copy,
        ]))
        let scene = try ShareCopyScene(app: app, checker: checker, directory: MeAppFixture.localDirectory(suiteName))
        scene.clipboard.purchaseSource = source
        return scene
    }

    private func issue(_ page: ProductSharePageConfig) throws -> ShareCopyReceipt {
        XCTAssertTrue(page.canCopy)
        page.copy(fullText: false)
        let receipt = try XCTUnwrap(page.visibleCopy)
        XCTAssertEqual(receipt.text, token)
        XCTAssertTrue(receipt.offersWechat)
        return receipt
    }

    private func assertBlocked(_ page: ProductSharePageConfig, in scene: ShareCopyScene) {
        XCTAssertFalse(page.canCopy)
        for full in [true, false] {
            page.copy(fullText: full)
            XCTAssertNil(page.copyReceipt)
            XCTAssertNil(page.visibleCopy)
        }
        XCTAssertTrue(scene.board.values.isEmpty)
        XCTAssertEqual(scene.board.statusChecks, 0)
        XCTAssertEqual(scene.board.opens, 0)
        XCTAssertEqual(scene.board.events, [.generated(success: true)])
        XCTAssertEqual(requests("POST", "/v1/shares").count, 1)
    }

    private func assertFirstCopyWorks(_ page: ProductSharePageConfig, in scene: ShareCopyScene) throws {
        let fresh = try issue(page)
        XCTAssertEqual(scene.board.values, [token])
        XCTAssertEqual(scene.board.statusChecks, 1)
        page.openWechat(fresh.id)
        XCTAssertEqual(scene.board.statusChecks, 2)
        XCTAssertEqual(scene.board.opens, 1)
        XCTAssertEqual(requests("POST", "/v1/shares").count, 1)
    }

    /// 恢复后先交付旧按钮回调，避免测试通过读 visibleCopy 或再点复制提前清除旧凭条。
    private func assertRetired(_ old: ShareCopyReceipt, _ page: ProductSharePageConfig,
                               in scene: ShareCopyScene) throws {
        let board = scene.board
        page.openWechat(old.id)
        XCTAssertEqual(board.opens, 0)
        XCTAssertEqual(board.statusChecks, 1)
        XCTAssertEqual(board.values, [token])
        XCTAssertNil(page.visibleCopy)
        let fresh = try issue(page)
        XCTAssertNotEqual(fresh.id, old.id)
        XCTAssertEqual(board.values, [token, token])
        XCTAssertEqual(board.statusChecks, 2)
        page.openWechat(old.id)
        XCTAssertEqual(page.visibleCopy?.id, fresh.id)
        XCTAssertEqual(board.opens, 0)
        XCTAssertEqual(board.statusChecks, 2)
        page.openWechat(fresh.id)
        XCTAssertEqual(board.statusChecks, 3)
        XCTAssertEqual(board.opens, 1)
        XCTAssertEqual(requests("POST", "/v1/shares").count, 1)
    }

    func testMaintenanceBlocksBothWritesAndProbesUntilRecovery() async throws {
        let source = SharePlatformChanges()
        let scene = try await mounted(source)
        defer { scene.close() }
        let page = try await scene.open()
        source.set("taobao", "maintenance")
        assertBlocked(page, in: scene)
        source.set("taobao", "on")
        try assertFirstCopyWorks(page, in: scene)
    }

    func testMaintenanceAndRecoveryBetweenRendersRetiresOldButton() async throws {
        let source = SharePlatformChanges()
        let scene = try await mounted(source)
        defer { scene.close() }
        let page = try await scene.open()
        let old = try issue(page)
        source.set("taobao", "maintenance")
        source.set("taobao", "on")
        try assertRetired(old, page, in: scene)
    }

    func testOtherPlatformChangesPreserveCurrentConfirmation() async throws {
        let source = SharePlatformChanges()
        let scene = try await mounted(source)
        defer { scene.close() }
        let page = try await scene.open()
        let old = try issue(page)
        source.set("jd", "maintenance")
        XCTAssertTrue(page.canCopy)
        XCTAssertEqual(page.visibleCopy?.id, old.id)
        source.set("jd", "on")
        XCTAssertEqual(page.visibleCopy?.id, old.id)
        XCTAssertEqual(scene.board.statusChecks, 1)
        page.openWechat(old.id)
        XCTAssertEqual(scene.board.values, [token])
        XCTAssertEqual(scene.board.statusChecks, 2)
        XCTAssertEqual(scene.board.opens, 1)
    }

    func testRevokedPromotionBlocksBothWritesAndProbesUntilRecovery() async throws {
        let scene = try await mounted()
        defer { scene.close() }
        let page = try await scene.open()
        let me = scene.app.me
        let owner = me.currentIdentity
        me.promotionBlocked = true
        XCTAssertFalse(me.canPromote)
        assertBlocked(page, in: scene)
        me.promotionBlocked = false
        XCTAssertTrue(me.canPromote)
        XCTAssertEqual(me.currentIdentity, owner)
        try assertFirstCopyWorks(page, in: scene)
    }

    func testPromotionRevokedAndRestoredBetweenRendersRetiresOldButton() async throws {
        let scene = try await mounted()
        defer { scene.close() }
        let page = try await scene.open()
        let old = try issue(page)
        let me = scene.app.me
        let owner = me.currentIdentity
        me.promotionBlocked = true
        XCTAssertFalse(me.canPromote)
        me.promotionBlocked = false
        XCTAssertTrue(me.canPromote)
        XCTAssertEqual(me.currentIdentity, owner)
        try assertRetired(old, page, in: scene)
    }

    func testSameAccountLosingAndRegainingInviteCodeRetiresOldButton() async throws {
        let scene = try await mounted()
        defer { scene.close() }
        let page = try await scene.open()
        let old = try issue(page)
        let me = scene.app.me
        let owner = me.currentIdentity
        let repo = me.deps.repo
        let code = try XCTUnwrap(repo.me(of: owner)?.inviteCode)
        for invite in [nil, code] as [String?] {
            let version = repo.state.version
            script.ok("GET /v1/me", MeSamples.me(invite: invite))
            me.ensurePromotionStatus(force: true)
            await waitUntil("本地会员资料未完成更新") { repo.state.version > version && repo.inFlight == 0 }
            let profile = try XCTUnwrap(repo.me(of: owner))
            XCTAssertEqual(me.currentIdentity, owner)
            XCTAssertEqual(profile.inviteCode, invite)
            XCTAssertEqual(me.canPromote, invite != nil)
        }
        try assertRetired(old, page, in: scene)
    }

    /// 写入已经发生，但在替身返回前资格有过一次中断，不能继续探测或产生可操作的确认。
    func testMaintenanceDuringWritePreventsProbeEvenAfterImmediateRecovery() async throws {
        let source = SharePlatformChanges()
        let scene = try await mounted(source)
        defer { scene.close() }
        let page = try await scene.open()
        scene.board.onWrite = {
            source.set("taobao", "maintenance")
            source.set("taobao", "on")
        }
        page.copy(fullText: false)
        scene.board.onWrite = nil
        XCTAssertEqual(scene.board.values, [token])
        XCTAssertEqual(scene.board.statusChecks, 0)
        XCTAssertEqual(scene.board.opens, 0)
        XCTAssertNil(page.copyReceipt)
        XCTAssertNil(page.visibleCopy)
        let fresh = try issue(page)
        page.openWechat(fresh.id)
        XCTAssertEqual(scene.board.values, [token, token])
        XCTAssertEqual(scene.board.statusChecks, 2)
        XCTAssertEqual(scene.board.opens, 1)
    }

    func testPromotionLostDuringWechatProbeCannotOpenEvenAfterImmediateRecovery() async throws {
        let scene = try await mounted()
        defer { scene.close() }
        let page = try await scene.open()
        let old = try issue(page)
        let probe = page.wechatStatus
        let me = scene.app.me
        page.wechatStatus = {
            let status = probe()
            me.promotionBlocked = true
            me.promotionBlocked = false
            return status
        }
        page.openWechat(old.id)
        page.wechatStatus = probe
        XCTAssertEqual(scene.board.statusChecks, 2)
        XCTAssertEqual(scene.board.opens, 0)
        XCTAssertEqual(scene.board.values, [token])
        XCTAssertNil(page.visibleCopy)
        let fresh = try issue(page)
        XCTAssertNotEqual(fresh.id, old.id)
        page.openWechat(fresh.id)
        XCTAssertEqual(scene.board.statusChecks, 4)
        XCTAssertEqual(scene.board.opens, 1)
    }
}
