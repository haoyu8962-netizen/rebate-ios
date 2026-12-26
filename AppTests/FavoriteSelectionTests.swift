@testable import Couli
import CouliNetwork
import Foundation
import ProductSearch
import XCTest

@MainActor
final class FavoriteSelectionTests: XCTestCase {
    private func row(_ index: Int, kind: String = "normal", invalid: Bool = false) -> DiscoveryFeed.Row {
        let key = "tb:\(index)"
        return DiscoveryFeed.Row(
            platform: "taobao", key: key, card: [
                "platform": "taobao", "product_key": key, "title": "Title", "availability": "ok", "age_sec": 5,
                "rebate_basis": kind, "rebate_min_fen": 20, "link_id": "do-not-send", "item_ref": "do-not-send",
            ], rank: nil, sales: nil, invalid: invalid
        )
    }

    func testUnavailableCombinedButNeverVisibleInShareOrSelectableAsOrdinaryRows() {
        let rows = [row(1), row(2, kind: "no_rebate"), row(3, invalid: true)]
        XCTAssertEqual(FavoriteFilter().visible(rows).map(\.key), ["tb:1"])
        XCTAssertTrue(rows[0].isFreshFavorite())
        for item in rows.dropFirst() {
            XCTAssertNil(item.detail)
            XCTAssertFalse(item.isFreshFavorite())
        }
        var state = FavoriteSelection()
        state.toggleMode()
        state.toggleAll(rows)
        XCTAssertEqual(state.selected, [rows[0].id])
        XCTAssertTrue(state.all(rows))
        state.ask(.unavailable, in: rows)
        XCTAssertEqual(state.count, 2)
        XCTAssertEqual(state.confirmation.first?.items.map(\.key), ["tb:2", "tb:3"])
        XCTAssertFalse(state.busy)
        state.cancel()
        XCTAssertEqual(state.selected, [rows[0].id])
    }

    func testCancelAndLateConfirmLeaveSelectionUnchanged() {
        let rows = [row(1), row(2)]
        var state = FavoriteSelection()
        state.toggleMode()
        state.toggleAll(rows)
        let more = rows + [row(3)]
        XCTAssertFalse(state.all(more))
        state.ask(.selected, in: more)
        let first = state.confirmation
        XCTAssertEqual(state.count, 2)
        state.cancel()
        state.confirm(first)
        XCTAssertFalse(state.busy)
        XCTAssertEqual(state.selected.count, 2)
        state.toggle(rows[0])
        state.ask(.selected, in: more)
        state.confirm(first)
        XCTAssertFalse(state.busy)
        XCTAssertEqual(state.count, 1)
        state.confirm(state.confirmation)
        XCTAssertTrue(state.busy)
        state.toggleMode()
        state.toggleAll(rows)
        XCTAssertTrue(state.managing)
        XCTAssertEqual(state.selected, [rows[1].id])
    }

    func testBatchBoundaryAndAllowedFields() throws {
        for count in [0, 1, 99, 100, 101, 200] {
            let rows = (0..<count).map { row($0) }
            let plan = FavoriteBatch.plan(rows + rows)
            XCTAssertEqual(plan.count, (count + 99) / 100)
            XCTAssertEqual(plan.flatMap(\.items).count, count)
            for batch in plan {
                let call = try XCTUnwrap(batch.call)
                let body = try XCTUnwrap(call.body?.data(using: .utf8))
                let payload = try XCTUnwrap(JSONSerialization.jsonObject(with: body) as? [String: [[String: String]]])
                XCTAssertEqual(call.operationId, "batchDeleteFavorites")
                XCTAssertEqual(call.idempotencyKey, batch.call?.idempotencyKey)
                XCTAssertEqual(Array(payload.keys), ["items"])
                let submitted = try XCTUnwrap(payload["items"])
                XCTAssertTrue((1...100).contains(submitted.count))
                for target in submitted {
                    XCTAssertEqual(Set(target.keys), ["platform", "product_key"])
                }
            }
        }
    }

    func testPartialFailureRetriesOnlyUnconfirmedItemsWithSameKey() throws {
        let rows = (0..<200).map { row($0) }
        var state = FavoriteSelection()
        state.toggleMode()
        state.toggleAll(rows)
        state.ask(.selected, in: rows)
        let plan = state.confirmation
        state.confirm(plan)
        let first = try XCTUnwrap(plan.first)
        let last = try XCTUnwrap(plan.last)
        state.finish(last, success: true)
        XCTAssertEqual(state.deleting.count, 2)
        state.finish(first, success: true)
        XCTAssertEqual(state.selected.count, 100)
        XCTAssertTrue(state.busy)
        state.finish(last, success: false)
        XCTAssertFalse(state.busy)
        state.ask(.selected, in: rows)
        XCTAssertEqual(state.confirmation, [last])
        state.confirm(state.confirmation)
        state.finish(last, success: true)
        XCTAssertTrue(state.selected.isEmpty)
        XCTAssertFalse(state.busy)
    }

    func testListAppendRemovalPreservesCursorAndRejectsRepeatedIds() throws {
        var feed = DiscoveryFeed(platform: nil)
        let first = row(1)
        let element: [String: Any] = [
            "platform": first.platform, "product_key": first.key, "product_card": first.card, "invalid": false,
        ]
        let data = try JSONSerialization.data(withJSONObject: ["items": [element, element], "next_cursor": "2&="])
        XCTAssertTrue(feed.append(data))
        XCTAssertEqual(feed.rows.count, 1)
        XCTAssertFalse(feed.append(data))
        feed.removeFavorites([try XCTUnwrap(first.target)])
        XCTAssertTrue(feed.rows.isEmpty)
        XCTAssertEqual(feed.call().query, "cursor=2%26%3D")
    }

    func testOldLinkAndOldRevisionCannotOverwriteNewQuote() throws {
        var feed = DiscoveryFeed()
        let first = row(1)
        let element: [String: Any] = [
            "platform": first.platform, "product_key": first.key, "product_card": first.card, "invalid": false,
        ]
        let data = try JSONSerialization.data(withJSONObject: ["items": [element], "next_cursor": NSNull()])
        XCTAssertTrue(feed.append(data))
        for key in ["link_id", "item_ref"] {
            var obsolete = first.card
            obsolete[key] = "stale"
            feed.patch(obsolete) { XCTFail("旧报价不能动新卡"); return $0 }
        }
        feed.patch(first.card) { card in
            var fresh = card
            fresh["client_card_rev"] = 1
            fresh["final_price_fen"] = 4990
            return fresh
        }
        feed.patch(first.card) { XCTFail("已过期的响应不应覆盖新价格"); return $0 }
        XCTAssertEqual(feed.rows.first?.card["final_price_fen"] as? Int, 4990)
    }

    func testEventPropagationDoesNotSurviveAccountOrEnvironmentChange() throws {
        let target = try XCTUnwrap(row(1).target)
        let events = FavoriteUpdates()
        let owner = RequestOwnership(account: "A", generation: 1, epoch: 3)
        let other = RequestOwnership(account: "B", generation: 2, epoch: 3)
        let switched = RequestOwnership(account: "A", generation: 1, epoch: 4)
        events.record([target], saved: true, expected: owner)
        XCTAssertEqual(events.saved(target, since: 0, expected: owner), true)
        let start = events.revision
        XCTAssertNil(events.saved(target, since: start, expected: owner))
        XCTAssertNil(events.saved(target, since: 0, expected: other))
        XCTAssertNil(events.saved(target, since: 0, expected: switched))
        events.record([target], saved: false, expected: owner)
        XCTAssertEqual(events.saved(target, since: start, expected: owner), false)
        events.reset(ifDifferent: other)
        XCTAssertNil(events.saved(target, since: 0, expected: owner))
    }
}

extension FavoriteSelectionTests {
    func testStoppedFavoriteDropsOutOfSelectionWithoutJoiningDeletion() throws {
        let products = ProductSession()
        var feed = DiscoveryFeed()
        let items: [[String: Any]] = [row(1), row(2), row(3, invalid: true)].map { row in
            ["platform": row.platform, "product_key": row.key, "product_card": row.card, "invalid": row.invalid]
        }
        let data = try JSONSerialization.data(withJSONObject: ["items": items, "next_cursor": "still-more"])
        XCTAssertTrue(feed.append(data))
        var state = FavoriteSelection()
        state.toggleMode()
        state.toggleAll(feed.rows)
        XCTAssertEqual(state.selected.count, 2)
        products.record(try XCTUnwrap(ProductStop(item: row(1).card, reason: .noRebate, duringPurchase: true)))
        feed.refresh(using: products)
        state.reconcile(feed.rows.filter { !$0.unavailable })
        XCTAssertEqual(feed.cursor, "still-more")
        XCTAssertEqual(state.selected, [row(2).id])
        state.ask(.unavailable, in: feed.rows)
        XCTAssertEqual(state.count, 1)
        XCTAssertEqual(state.confirmation.first?.items.first?.key, row(3).key)
    }

    func testStoppedRankingKeepsPlatformRanksAndOtherCardsKeepTheirOwnLink() throws {
        let products = ProductSession()
        var feed = DiscoveryFeed(platform: "taobao")
        let items: [[String: Any]] = [1, 2, 3].map { index in
            ["rank": index, "product_card": row(index).card]
        }
        let data = try JSONSerialization.data(withJSONObject: [
            "items": items, "next_cursor": "next", "channel": "source", "categories": [], "notice_key": "rank.notice",
        ])
        XCTAssertTrue(feed.append(data))
        products.record(try XCTUnwrap(ProductStop(item: row(2).card, reason: .offShelf, duringPurchase: true)))
        var changed = row(3).card
        changed["link_id"] = "not-the-ranking-link"
        changed["final_price_fen"] = 2500
        products.reprice(changed)
        feed.refresh(using: products)
        XCTAssertEqual(feed.rows.compactMap(\.rank), [1, 3])
        XCTAssertEqual(feed.rows.last?.card["link_id"] as? String, "do-not-send")
        XCTAssertEqual(feed.rows.last?.card["final_price_fen"] as? Int, 2500)
        XCTAssertEqual(feed.cursor, "next")
    }

    func testStoppingLastRankStillRejectsRepeatedRankAndAllowsNext() throws {
        let products = ProductSession()
        var feed = DiscoveryFeed(platform: "taobao")
        func page(_ rank: Int, _ next: String) throws -> Data {
            try JSONSerialization.data(withJSONObject: [
                "items": [["rank": rank, "product_card": row(rank).card]],
                "next_cursor": next, "channel": "source", "categories": [], "notice_key": "rank.notice",
            ])
        }
        XCTAssertTrue(try feed.append(page(2, "next")))
        products.record(try XCTUnwrap(ProductStop(item: row(2).card, reason: .offShelf, duringPurchase: true)))
        feed.refresh(using: products)
        XCTAssertTrue(feed.rows.isEmpty)
        XCTAssertFalse(try feed.append(page(2, "other")))
        XCTAssertTrue(try feed.append(page(3, "other")))
        XCTAssertEqual(feed.rows.compactMap(\.rank), [3])
    }
}
