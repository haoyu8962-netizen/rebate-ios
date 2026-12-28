@testable import Couli
import DesignSystem
import Foundation
import OrderCore
import Orders
import UIKit
import XCTest

/// UIS-06。首次挂载前只在当前测试账号和登录代次的真实缓存目录放上一份旧第一页。
/// 不先开列表、不切分段、不点筛选、不主动调用读取，首轮只由 OrderListRouteView 出现触发。
@MainActor
final class OrderColdStaleAnnouncementTests: OrderPageAnnouncementTestCase {
    private let canvas = OrderVisualHost.Canvas(height: 1200)
    private let first = OrderVisualStub.Recorded(method: "GET", path: "/v1/orders", query: ["scope": "self"])

    func testColdDefaultWithOrdersAnnouncesOnlyDatedBannerAndDoesNotRefocusOnRemount() async throws {
        try await coldOffline(empty: false)
    }

    func testColdDefaultWithCachedEmptyPageAlsoAnnouncesOnlyDatedBannerWithoutReplay() async throws {
        try await coldOffline(empty: true)
    }

    func testColdOnlineContentDoesNotAnnounceAnUpdateOrEnd() async throws {
        try await online(empty: false)
    }

    func testColdOnlineEmptyDoesNotAnnounceAUserInitiatedResult() async throws {
        try await online(empty: true)
    }

    func testAutomaticSecondTransmissionRecoversBeforeStaleAndRemainsSilent() async throws {
        let freshRows = try orders(2...2)
        let (page, receipt) = try seeded(empty: false, script: .init(pages: ["self": .offline]))
        await page.showList(canvas)
        await afterDisconnect(0, key: "self", reply: .data(freshRows))
        try await settled(page)
        let list = try XCTUnwrap(page.orders.listConfig?.controller)
        XCTAssertEqual(calls, [first, first])
        XCTAssertEqual(list.readSequence, 1)
        XCTAssertEqual(list.snapshot.successfulRead, 1)
        XCTAssertEqual(list.snapshot.items.map(\.orderId), ["LOCAL_2"])
        XCTAssertNotEqual(list.snapshot.items, receipt.data.items)
        XCTAssertNil(list.snapshot.staleAt)
        XCTAssertNil(page.probes["orders.stale.text"])
        XCTAssertNil(page.probes["orders.pageError"])
        await quietWindow(0.4)
        silent("传输层首试失败、自动补发成功，不曾进入缓存态")
        XCTAssertTrue(focus.focused.isEmpty)
    }

    private func coldOffline(empty: Bool) async throws {
        let (page, receipt) = try seeded(empty: empty, script: .init(offline: true))
        await page.showList(canvas)
        try await settled(page, .stale)
        let config = try XCTUnwrap(page.orders.listConfig)
        let list = config.controller
        let state = list.snapshot
        XCTAssertTrue(list.ownerCurrent)
        XCTAssertEqual(list.readSequence, 1)
        XCTAssertEqual(state.successfulRead, 1)
        XCTAssertEqual(calls, [first, first], "断网后自动补发一次，仍只是一轮第一页读取")
        XCTAssertTrue(state.query.isDefaultView)
        XCTAssertEqual(state.query.scope, "self")
        XCTAssertNil(state.nextCursor)
        XCTAssertNil(state.error)
        XCTAssertNil(state.pageError)
        XCTAssertEqual(state.items, receipt.data.items)
        XCTAssertEqual(state.items.isEmpty, empty)
        XCTAssertEqual(state.staleAt, receipt.fetchedAt)
        XCTAssertGreaterThan(config.now(), receipt.fetchedAt)
        let stamp = CouliFormat.timeListPast(epochMillis: receipt.fetchedAt, nowEpochMillis: config.now())
        let banner = config.texts.format("net.stale_data", ["time": stamp])
        let network = config.texts.text(OrderErrorAction.networkKey)
        XCTAssertFalse(stamp.isEmpty)
        XCTAssertTrue(banner.contains(stamp))
        XCTAssertFalse(network.isEmpty)
        XCTAssertNotEqual(network, banner)
        try checkBanner(page, text: banner, tail: network, empty: empty)
        XCTAssertTrue(focus.focused.isEmpty, "首次显示不能抢焦 \(focus.focused)")
        await one(banner)
        A11yAudit.finishAnnouncement(network)
        // 真翻页的读屏等待有 8 秒兜底。缓存页即使收到同文案的结束通知或等过兜底也不应移焦。
        await quietWindow(empty ? 0.4 : 8.5)
        silent("只播时间黄条，不补播网络错误、列表更新、空态或页尾")
        XCTAssertTrue(focus.focused.isEmpty, "缓存页不得请求移焦到页尾 \(focus.focused)")
        try await remountWithoutReading(page, state: state, list: list)
        try checkBanner(page, text: banner, tail: network, empty: empty)
        XCTAssertEqual(calls, [first, first])
        let owner = list.owner
        XCTAssertEqual(page.orders.cache.readList(account: owner.account, loginEpoch: owner.loginEpoch,
                                                  scope: "self"), receipt)
    }

    private func seeded(empty: Bool, script: OrderVisualStub.Script) throws -> (OrderVisualHost, CachedOrderList) {
        let page = try fresh(script)
        let sink = focus
        page.probes.probe = A11yProbes.addingFocus(to: page.probes.probe) { sink.recordFocus($0) }
        let owner = page.orders.currentOwner()
        let account = try XCTUnwrap(owner.account)
        let epoch = try XCTUnwrap(owner.loginEpoch)
        let raw = try payload(empty: empty)
        let data = try XCTUnwrap(OrderJSON.listData(raw))
        let at = try OrderVisualData.staleAtMillis()
        page.orders.cache.writeList(account: account, loginEpoch: epoch, scope: "self", data: data, fetchedAt: at)
        let receipt = try XCTUnwrap(page.orders.cache.readList(account: account, loginEpoch: epoch, scope: "self"))
        XCTAssertEqual(receipt.data.items.map(\.orderId), empty ? [] : ["LOCAL_1"])
        XCTAssertEqual(receipt.fetchedAt, at)
        XCTAssertNil(page.orders.listConfig)
        XCTAssertNil(page.window)
        XCTAssertTrue(calls.isEmpty)
        silent("尚未挂载订单页")
        return (page, receipt)
    }

    private func checkBanner(_ page: OrderVisualHost, text: String, tail: String, empty: Bool) throws {
        let window = try XCTUnwrap(page.window)
        XCTAssertEqual(page.probes["orders.stale.text"]?.text, text)
        let matches = A11yTree.elements(window).filter { $0.label == text && window.bounds.intersects($0.frame) }
        XCTAssertEqual(matches.count, 1, "真实页面应有一条带缓存时间的黄条")
        XCTAssertEqual(page.probes["order.card.LOCAL_1"] != nil, !empty)
        try visible("orders.pageError", equals: tail, page: page)
        for id in ["orders.stale.retry", "orders.pageRetry"] {
            let retry = try button(id, on: page)
            XCTAssertTrue(window.bounds.intersects(retry.frame), id)
        }
    }

    private func payload(empty: Bool) throws -> [String: Any] {
        if empty {
            return OrderVisualStub.emptyPage
        }
        return try orders(1...1)
    }

    private func online(empty: Bool) async throws {
        let raw = try payload(empty: empty)
        let (page, config) = try await start(.init(pages: ["self": .data(raw)]),
                                             phase: empty ? .empty : .content, canvas: canvas)
        let list = config.controller
        let state = list.snapshot
        XCTAssertEqual(state.items.map(\.orderId), empty ? [] : ["LOCAL_1"])
        XCTAssertEqual(state.successfulRead, 1)
        XCTAssertNil(state.staleAt)
        XCTAssertNil(page.probes["orders.stale.text"])
        XCTAssertNil(page.probes["orders.pageError"])
        XCTAssertEqual(calls, [first])
        silent("在线首次自动读取")
        XCTAssertTrue(focus.focused.isEmpty)
        try await remountWithoutReading(page, state: state, list: list)
        XCTAssertEqual(calls, [first])
    }

    private func remountWithoutReading(_ page: OrderVisualHost, state: OrderListSnapshot,
                                       list: OrderListController) async throws {
        let oldWindow = try XCTUnwrap(page.window)
        await page.remount(.init(height: 1200, dark: true))
        try await settled(page, state.phase)
        XCTAssertFalse(oldWindow === page.window)
        XCTAssertTrue(page.orders.listConfig?.controller === list)
        XCTAssertEqual(list.readSequence, 1)
        XCTAssertEqual(list.snapshot, state)
        await quietWindow(0.4)
        silent("同一结果换窗口重挂不应再播")
        XCTAssertTrue(focus.focused.isEmpty, "重挂不能抢焦 \(focus.focused)")
    }
}
