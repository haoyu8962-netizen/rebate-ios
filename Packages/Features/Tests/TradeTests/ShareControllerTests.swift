import CouliNetwork
import Foundation
@testable import Trade
import XCTest

/// APP-13s 分享商品页执行器（实现者单元测试，不连网、不起模拟器界面）：选图与分享序号（F5）、幂等键（同页重试沿用、重进换新、
/// 迟到回包丢弃，F2）、预览开关前后选择与已编辑文案不变（F4）、系统分享交接载荷（F6）、文案勾选与编辑覆盖（F3）。
/// 共用夹具（本身没有用例）。
@MainActor
class ShareControllerTestCase: XCTestCase {
    /// 当前会话（测试里换账号 = 改这里）。
    final class Session {
        var account = "user-A"
        var generation: UInt64 = 1

        var ownership: RequestOwnership {
            RequestOwnership(account: account, generation: generation, epoch: 0)
        }
    }

    struct Rig {
        let api: FakeTradeApi
        let controller: ShareController
        let session: Session
        let root: URL
    }

    nonisolated static let red = Data([0x89, 0x50, 0x4E, 0x47, 0x01])
    nonisolated static let blue = Data([0x89, 0x50, 0x4E, 0x47, 0x02])
    static let urls = ["https://img.test/1.png", "https://img.test/2.png"]

    var roots: [URL] = []

    override func tearDown() async throws {
        for root in roots {
            try? FileManager.default.removeItem(at: root)
        }
    }

    func rig(keys: [String] = ["K1", "K2", "K3", "K4"], session: Session = Session()) -> Rig {
        let api = FakeTradeApi()
        var pool = keys
        let store = ShareImageStore(fetch: { url in
            url.lastPathComponent == "1.png" ? Self.red : Self.blue
        }, decode: { _ in NSObject() })
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("share-tests-\(UUID().uuidString)")
        roots.append(root)
        let controller = ShareController(
            request: .init(platform: "taobao", productKey: "tb:milk", itemRef: "ref-milk", sourceLinkId: "L0"),
            api: api, images: store,
            keyGenerator: { pool.isEmpty ? "K-extra" : pool.removeFirst() },
            ownershipNow: { session.ownership },
            fallbackBasis: { $0 ? "basis-coupon" : "basis-general" },
            files: ShareHandoffFiles(root: root)
        )
        return Rig(api: api, controller: controller, session: session, root: root)
    }

    static func materials(link: String = "S1", images: [String] = urls, tpwd: String? = "TPWD") -> TradeObject {
        var parts: TradeObject = [
            "title": "T", "price_line": "P", "pre_coupon_line": "PC", "coupon_line": "C", "link_line": NSNull(),
        ]
        parts["tpwd_line"] = tpwd.map { "copy \($0)" } ?? NSNull()
        return [
            "link_id": link, "share_url": "https://s.test/\(link)", "tpwd": tpwd ?? NSNull(), "poster_url": NSNull(),
            "images": images.map { ["url": $0] },
            "copy": [
                "default_text": "T\nP\nPC\nC\ncopy TPWD\nBASIS", "parts": parts,
                "include_default": ["title", "price_line", "pre_coupon_line", "coupon_line", "tpwd_line"],
            ],
            "est_promo": ["rebate_min_fen": 210, "rebate_max_fen": 210, "rebate_basis": "normal"],
            "quoted_at": "2026-12-01T10:00:00+08:00",
        ]
    }

    func waitUntil(
        _ what: String, file: StaticString = #filePath, line: UInt = #line, _ condition: () -> Bool
    ) async {
        for _ in 0..<300 where !condition() {
            try? await Task.sleep(nanoseconds: 10_000_000)
        }
        XCTAssertTrue(condition(), "等待超时：\(what)", file: file, line: line)
    }

    func shareCalls(_ api: FakeTradeApi) -> [ApiCall] {
        api.calls(ShareOperations.createShare)
    }

    /// 进页生成并回成功，等两张图都加载完。
    func ready(_ rig: Rig) async {
        rig.controller.start()
        await waitUntil("发出 createShare") { shareCalls(rig.api).count == 1 }
        rig.api.reply(0, TradeFixtures.ok(Self.materials()))
        await waitUntil("生成成功") { rig.controller.phase == .ready }
        await waitUntil("两张图加载完") { rig.controller.images.isLoaded(0) && rig.controller.images.isLoaded(1) }
    }
}

/// 选图与分享序号（F5）、幂等键（F2）。
@MainActor
final class ShareSelectionAndKeyTests: ShareControllerTestCase {
    // MARK: - F5 选图与序号

    /// 分享顺序 = 勾选先后；取消某张后后面的序号前移；全选按网格顺序补上没选的。
    func testSelectionOrderFollowsTickOrderAndRenumbersAfterUntick() {
        var selection = ShareSelection(count: 4)
        selection.toggle(2)
        selection.toggle(0)
        selection.toggle(3)
        XCTAssertEqual(selection.order, [2, 0, 3])
        XCTAssertEqual([selection.number(of: 2), selection.number(of: 0), selection.number(of: 3)], [1, 2, 3])
        selection.toggle(2)
        XCTAssertEqual(selection.order, [0, 3])
        XCTAssertEqual(selection.number(of: 0), 1, "取消第 1 个后，后面的序号前移")
        XCTAssertEqual(selection.number(of: 3), 2)
        XCTAssertNil(selection.number(of: 2))
        selection.selectAll()
        XCTAssertEqual(selection.order, [0, 3, 1, 2], "全选：已选次序不变，没选的按网格顺序补到末尾")
        selection.toggle(9)
        XCTAssertEqual(selection.order.count, 4, "越界不处理")
    }

    /// 执行器：第 1 张加载成功默认选中；没加载成功的不能选；全选只补已加载的；动过选图后不再给默认。
    func testControllerSelectionDefaultsAndOnlyLoadedImagesAreSelectable() async {
        let rig = rig()
        await ready(rig)
        let controller = rig.controller
        XCTAssertEqual(controller.selection.order, [0], "第 1 张默认选中")
        controller.toggleImage(0)
        controller.toggleImage(1)
        controller.toggleImage(0)
        XCTAssertEqual(controller.selection.order, [1, 0], "先蓝后红")
        XCTAssertEqual(controller.selection.number(of: 1), 1)
        XCTAssertEqual(controller.selection.number(of: 0), 2)
        XCTAssertTrue(controller.allSelected)

        let failing = ShareImageStore(fetch: { _ in throw URLError(.badServerResponse) }, decode: { _ in NSObject() })
        let other = ShareController(
            request: .init(platform: "taobao", productKey: "tb:milk"), api: rig.api, images: failing,
            files: ShareHandoffFiles(root: rig.root)
        )
        other.start()
        await waitUntil("第二页发出") { shareCalls(rig.api).count == 2 }
        rig.api.reply(1, TradeFixtures.ok(Self.materials()))
        await waitUntil("第二页成功") { other.phase == .ready }
        await waitUntil("图片失败") { failing.state(0) == .failed && failing.state(1) == .failed }
        other.toggleImage(1)
        other.selectAll()
        XCTAssertEqual(other.selection.order, [], "加载失败的图不能选（交给系统的必须是本页显示的那份字节）")
    }

    // MARK: - F2 幂等键

    /// 回包丢失（传输失败）后本页【重试】沿用原键；成功后拿到同一条物料。重复 start 合并，生成中重试不另发。
    func testRetryAfterLostResponseReusesTheSameKey() async {
        let rig = rig()
        rig.controller.start()
        rig.controller.start()
        await waitUntil("发出 createShare") { shareCalls(rig.api).count == 1 }
        rig.controller.retry()
        XCTAssertEqual(shareCalls(rig.api).count, 1, "生成中重复操作合并，不另发")
        rig.api.reply(0, .transportFailure(kind: "disconnect", httpStatus: nil, idempotencyKey: "K1",
                                           pendingKeyUnknown: false))
        await waitUntil("失败") { rig.controller.phase == .failed(.unavailable(code: nil, reason: "disconnect")) }
        rig.controller.retry()
        await waitUntil("重试发出") { shareCalls(rig.api).count == 2 }
        XCTAssertEqual(shareCalls(rig.api).map(\.idempotencyKey), ["K1", "K1"], "同页重试沿用原键")
        XCTAssertEqual(shareCalls(rig.api)[0].body, shareCalls(rig.api)[1].body, "同键同体")
        XCTAssertEqual(
            shareCalls(rig.api)[0].body,
            #"{"item_ref":"ref-milk","platform":"taobao","product_key":"tb:milk","source_link_id":"L0"}"#
        )
        XCTAssertEqual(rig.api.expected(ShareOperations.createShare), [rig.session.ownership, rig.session.ownership],
                       "请求带固定归属交网络层比较")
        rig.api.reply(1, TradeFixtures.ok(Self.materials(link: "S1")))
        await waitUntil("成功") { rig.controller.phase == .ready }
        XCTAssertEqual(rig.controller.materials?.linkId, "S1")
    }

    /// 50303 等暂时失败（服务端不存）同键重试；30101 / 30111 与其他 3xxxx（服务端按键重放）之后的重试换新键。
    func testStoredRefusalsRenewTheKeyButTemporaryFailuresDoNot() async {
        let rig = rig()
        rig.controller.start()
        await waitUntil("第 1 次") { shareCalls(rig.api).count == 1 }
        rig.api.reply(0, TradeFixtures.fail(50303))
        await waitUntil("50303") { rig.controller.phase == .failed(.unavailable(code: 50303, reason: nil)) }
        rig.controller.retry()
        await waitUntil("第 2 次") { shareCalls(rig.api).count == 2 }
        rig.api.reply(1, TradeFixtures.fail(30101, ["state": "s"]))
        await waitUntil("30101") { rig.controller.phase == .failed(.authRequired(code: 30101)) }
        rig.controller.retry()
        await waitUntil("第 3 次") { shareCalls(rig.api).count == 3 }
        rig.api.reply(2, TradeFixtures.fail(30141))
        await waitUntil("30141") { rig.controller.phase == .failed(.refused(code: 30141, reason: nil)) }
        rig.controller.retry()
        await waitUntil("第 4 次") { shareCalls(rig.api).count == 4 }
        XCTAssertEqual(shareCalls(rig.api).map(\.idempotencyKey), ["K1", "K1", "K2", "K3"])
    }

    /// 退出后再进：新页面实例、新键（同一商品）。
    func testReenteringThePageUsesANewKey() async {
        let session = Session()
        let first = rig(keys: ["A1"], session: session)
        first.controller.start()
        await waitUntil("第一页发出") { shareCalls(first.api).count == 1 }
        first.controller.leave()
        let second = rig(keys: ["B1"], session: session)
        second.controller.start()
        await waitUntil("第二页发出") { shareCalls(second.api).count == 1 }
        XCTAssertEqual(shareCalls(first.api).first?.idempotencyKey, "A1")
        XCTAssertEqual(shareCalls(second.api).first?.idempotencyKey, "B1")
        XCTAssertNotEqual(first.controller.idempotencyKey, second.controller.idempotencyKey)
    }

    /// 迟到的旧回包丢弃：离开页面后的回包不改页面；回包到达时已换账号的丢弃，之后的重试按新归属、新键。
    func testLateResponsesAfterLeaveOrAccountSwitchAreDropped() async {
        let left = rig()
        left.controller.start()
        await waitUntil("发出") { shareCalls(left.api).count == 1 }
        left.controller.leave()
        left.api.reply(0, TradeFixtures.ok(Self.materials()))
        try? await Task.sleep(nanoseconds: 100_000_000)
        XCTAssertNil(left.controller.materials, "离开后的回包丢弃")
        XCTAssertEqual(left.controller.phase, .generating)

        let switched = rig()
        switched.controller.start()
        await waitUntil("发出") { shareCalls(switched.api).count == 1 }
        switched.session.account = "user-B"
        switched.session.generation += 1
        switched.api.reply(0, TradeFixtures.ok(Self.materials(link: "OLD")))
        await waitUntil("丢弃旧账号回包") {
            if case .failed = switched.controller.phase {
                true
            } else {
                false
            }
        }
        XCTAssertNil(switched.controller.materials, "换号后的旧回包不能填进本页")
        switched.controller.retry()
        await waitUntil("重试发出") { shareCalls(switched.api).count == 2 }
        XCTAssertEqual(shareCalls(switched.api).map(\.idempotencyKey), ["K1", "K2"], "换号后重试用新键")
        let pinned = switched.api.expected(ShareOperations.createShare)
        XCTAssertEqual(pinned.count, 2)
        XCTAssertEqual(pinned.last.flatMap(\.self), switched.session.ownership, "新键按新归属固定")
    }
}
