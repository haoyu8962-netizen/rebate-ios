import Clipboard
@testable import Couli
import Foundation
import Router
import Search
import XCTest

@MainActor
final class SearchFieldPasteTests: FollowupIos0730TestCase {
    func testRestorationDropsLinkParamsDraftAndPreviouslySubmittedToken() throws {
        let raw = "https://e.tb.cn/h.Demo01"
        let data = try XCTUnwrap(SearchPageState(input: raw).encoded())
        let saved = SearchRouteRestoration.Saved(entries: [
            .init(route: "Search", params: ["q": raw, "platform": "jd"], page: data),
        ])
        let routing = make().routing
        let restoration = SearchRouteRestoration(router: routing.router, defaults: defaults)
        restoration.replay(try JSONEncoder().encode(saved))
        let page = try XCTUnwrap(routing.router.path.last)
        XCTAssertEqual(page.params["platform"]?.stringValue, "jd")
        XCTAssertNil(page.params["q"])
        XCTAssertNil(restoration.pageState(for: page.id))
        var old = SearchPageState(input: "some title")
        old.conditions.keyword = "￥a12345678￥"
        restoration.save(old.encoded(), for: page.id)
        XCTAssertNil(restoration.pageState(for: page.id))
        let clean = try JSONDecoder().decode(SearchRouteRestoration.Saved.self, from: restoration.encoded)
        XCTAssertNil(clean.entries.first?.params["q"])
        XCTAssertNil(clean.entries.first?.page)
    }

    func testFieldDeliversExactlyOnceWithoutUploadNavigationOrResult() async throws {
        let fixture = make()
        let search = openSearchTyping(fixture)
        var values: [String] = []
        let receive = try XCTUnwrap(fixture.clipboard.beginSearchPaste(origin: search.id.uuidString) {
            if let value = $0 {
                values.append(value)
            }
        })
        XCTAssertTrue(fixture.clipboard.busy)
        XCTAssertNil(fixture.clipboard.beginSearchPaste(origin: search.id.uuidString, fill: { _ in }))
        receive(link)
        receive(invite)
        await settle()
        XCTAssertEqual(values, [link])
        XCTAssertFalse(fixture.clipboard.busy)
        XCTAssertNil(fixture.clipboard.result)
        XCTAssertEqual(fixture.api.sent, 0)
        XCTAssertEqual(fixture.routing.router.path.last?.id, search.id)
    }

    func testLateFillIsDroppedAcrossEveryOwnershipChange() throws {
        let changes: [(Fixture) -> Void] = [
            { $0.routing.router.path = [] },
            { $0.state.epoch += 1 },
            { $0.state.session += 1 },
            { $0.state.privacy = .basicMode },
            { $0.state.overlay = ClipboardSensitive.overlayStepUp },
            { $0.clipboard.sceneBackground(); $0.clipboard.sceneActive() },
        ]
        for change in changes {
            let fixture = make()
            let search = openSearchTyping(fixture)
            let receive = try XCTUnwrap(fixture.clipboard.beginSearchPaste(origin: search.id.uuidString) { _ in
                XCTFail("不得把迟到的系统文本给当前窗口")
            })
            change(fixture)
            receive(link)
            XCTAssertFalse(fixture.clipboard.busy)
            XCTAssertNil(fixture.clipboard.result)
            XCTAssertEqual(fixture.api.sent, 0)
        }
    }

    func testDisabledPlatformAndUnknownLinkNeverReachParser() async {
        for text in [link, "https://invalid.test/a", "￥ABCD12345￥"] {
            let fixture = make()
            let search = openSearchTyping(fixture)
            fixture.state.config = #"{"features":{"flags":{"clipboard.enabled.taobao":false}}}"#
            fixture.clipboard.submitSearchText(text, origin: search.id.uuidString, source: .searchField)
            await settle()
            XCTAssertEqual(fixture.api.sent, 0)
            XCTAssertEqual(Self.name(fixture.clipboard.result), "unrecognized")
            XCTAssertEqual(Self.text(fixture.clipboard.result), "暂不支持这个链接或平台")
        }
    }

    func testSubmitCallsParserOnceAndDropsResponseWhenPagePopped() async {
        let fixture = make()
        let search = openSearchTyping(fixture)
        fixture.api.hold()
        fixture.api.enqueue(Self.card())
        for _ in 0..<2 {
            fixture.clipboard.submitSearchText(link, origin: search.id.uuidString, source: .searchField)
        }
        await waitParses(fixture, sent: 1, settled: false)
        fixture.routing.router.path = []
        fixture.api.release()
        await waitParses(fixture, sent: 1)
        XCTAssertEqual(fixture.api.sent, 1)
        XCTAssertTrue(fixture.routing.router.path.isEmpty)
        XCTAssertNil(fixture.clipboard.result)
    }

    func testFieldRecognizesProductButDisabledSearchShowsSheetForSameLink() async {
        for disabled in [false, true] {
            let fixture = make()
            let search = openSearchTyping(fixture)
            fixture.api.enqueue(Self.card())
            if disabled {
                fixture.clipboard.pasted(entry: AppClipboard.searchDisabledLookup, text: link)
            } else {
                fixture.clipboard.submitSearchText(link, origin: search.id.uuidString, source: .searchField)
            }
            await waitParses(fixture, sent: 1)
            XCTAssertEqual(fixture.routing.router.path.last?.route, disabled ? AppClipboard.searchRoute :
                AppClipboard.productDetailRoute)
            XCTAssertEqual(Self.name(fixture.clipboard.result), disabled ? "cardList" : "nil")
        }
    }

    func testDisabledSearchInviteAsksBeforeBindingWithoutParseOrNavigation() async {
        let fixture = make()
        let search = openSearchTyping(fixture)
        fixture.clipboard.pasted(entry: AppClipboard.searchDisabledLookup, text: invite)
        await settle()
        XCTAssertEqual(Self.name(fixture.clipboard.result), "inviteConfirm")
        XCTAssertEqual(fixture.api.sent, 0)
        XCTAssertEqual(fixture.routing.router.path.last?.id, search.id)
    }

    func testDisablingPlatformBeforeSendOrDuringRequestDropsTheProduct() async {
        for inFlight in [false, true] {
            let fixture = make()
            let search = openSearchTyping(fixture)
            fixture.api.hold()
            fixture.api.enqueue(Self.card())
            fixture.clipboard.submitSearchText(link, origin: search.id.uuidString, source: .searchField)
            if inFlight {
                await waitParses(fixture, sent: 1, settled: false)
            }
            fixture.state.config = #"{"features":{"flags":{"clipboard.enabled.taobao":false}}}"#
            fixture.api.release()
            await waitParses(fixture, sent: inFlight ? 1 : 0)
            XCTAssertEqual(fixture.api.sent, inFlight ? 1 : 0)
            XCTAssertEqual(fixture.routing.router.path.last?.id, search.id)
            XCTAssertEqual(Self.text(fixture.clipboard.result), "暂不支持这个链接或平台")
        }
    }

    func testDisabledPlatformIsNotResentWhenRetrying() async throws {
        let fixture = make()
        let search = openSearchTyping(fixture)
        fixture.api.enqueue(Self.timeout(), Self.card())
        fixture.clipboard.submitSearchText(link, origin: search.id.uuidString, source: .searchField)
        await waitParses(fixture, sent: 1)
        let error = try XCTUnwrap(fixture.clipboard.result)
        fixture.state.config = #"{"features":{"flags":{"clipboard.enabled.taobao":false}}}"#
        fixture.clipboard.retryParse(error.id)
        await waitParses(fixture, sent: 1)
        XCTAssertEqual(fixture.api.sent, 1)
        XCTAssertEqual(Self.text(fixture.clipboard.result), "暂不支持这个链接或平台")
    }

    func testRetryRespectsOriginalDestinationAndOnlySafeProductNamePrefills() async throws {
        for disabled in [false, true] {
            let fixture = make()
            let search = openSearchTyping(fixture)
            fixture.api.enqueue(Self.timeout(), disabled ? Self.card() : businessFailure(30131))
            fixture.clipboard.submitSearchText(link, origin: search.id.uuidString, source: disabled ? .disabledSearch :
                .searchField)
            await waitParses(fixture, sent: 1)
            let error = try XCTUnwrap(fixture.clipboard.result)
            XCTAssertEqual(Self.name(error), "networkFailed")
            fixture.clipboard.retryParse(error.id)
            await waitParses(fixture, sent: 2)
            if disabled {
                XCTAssertEqual(Self.name(fixture.clipboard.result), "cardList")
            } else {
                guard case let .unrecognized(message, title) = fixture.clipboard.result?.kind else {
                    return XCTFail("缺少按商品名搜索入口")
                }
                XCTAssertEqual(message, "暂不支持这个链接或平台")
                XCTAssertEqual(title, "降噪蓝牙耳机")
            }
        }
    }

    func testFieldInviteIsNeverSentAndOnlyExplicitConfirmationCanSetThePendingCode() async throws {
        let fixture = make()
        let search = openSearchTyping(fixture)
        let clip = fixture.clipboard
        clip.submitSearchText(invite, origin: search.id.uuidString, source: .searchField)
        await settle()
        let first = try XCTUnwrap(clip.result)
        XCTAssertEqual(Self.name(first), "inviteConfirm")
        XCTAssertNil(clip.pendingInvite.peek())
        clip.dismissResult(first.id)
        clip.confirmInvite(first.id)
        XCTAssertNil(clip.pendingInvite.peek())
        clip.submitSearchText(invite, origin: search.id.uuidString, source: .searchField)
        XCTAssertNil(clip.result, "同一段邀请仍遵守 24 小时去重")
        clip.submitSearchText("邀请码 ABCD23", origin: search.id.uuidString, source: .searchField)
        let second = try XCTUnwrap(clip.result)
        XCTAssertNotEqual(first.id, second.id)
        clip.confirmInvite(first.id)
        XCTAssertNil(clip.pendingInvite.peek())
        clip.confirmInvite(second.id)
        XCTAssertEqual(clip.pendingInvite.peek(), "ABCD23")
        XCTAssertNil(clip.result)
        XCTAssertEqual(fixture.api.sent, 0)
        XCTAssertEqual(fixture.routing.router.path.last?.id, search.id)
    }

    func testFieldMaterialUploadsOnlyUniqueLinksAndRetryKeepsSingleMatchInSheet() async throws {
        let fixture = make()
        let search = openSearchTyping(fixture)
        let first = "https://e.tb.cn/h.Demo01"
        let second = "https://item.jd.com/123.html"
        let text = "【线报】「牛奶」 邀请码 K7M2QX " + second + " " + first + " " + second + " https://invalid.test"
        let body = ParseInputService.body(second + "\n" + first)
        fixture.api.enqueue(Self.disconnect(), Self.card())
        fixture.clipboard.submitSearchText(text, origin: search.id.uuidString, source: .searchField)
        await waitParses(fixture, sent: 1)
        XCTAssertEqual(fixture.api.sentBodies, [body])
        XCTAssertNil(fixture.clipboard.pendingInvite.peek())
        let popup = try XCTUnwrap(fixture.clipboard.result)
        fixture.clipboard.retryParse(popup.id)
        await waitParses(fixture, sent: 2)
        XCTAssertEqual(fixture.api.sentBodies, [body, body])
        XCTAssertEqual(Self.name(fixture.clipboard.result), "cardList")
        XCTAssertEqual(fixture.routing.router.path.last?.id, search.id)
    }

    func testFieldBatchPreservesBothResultsInOneOverlay() async {
        let fixture = make()
        let search = openSearchTyping(fixture)
        let links = "https://e.tb.cn/h.Demo01\nhttps://item.jd.com/123.html"
        let left = #"{"product_key":"tb:milk","platform":"taobao","item_ref":"ref-1","title":"牛奶"}"#
        let right = #"{"product_key":"jd:tea","platform":"jd","item_ref":"ref-2","title":"茶叶"}"#
        let reply = #"{"results":[{"card":\#(left)},{"card":\#(right)}]}"#
        fixture.api.enqueue(Self.success(reply, trace: trace))
        fixture.clipboard.submitSearchText(links, origin: search.id.uuidString, source: .searchField)
        await waitParses(fixture, sent: 1)
        XCTAssertEqual(fixture.api.sentBodies, [ParseInputService.body(links)])
        guard case let .cardList(rows, _) = fixture.clipboard.result?.kind else { return XCTFail("多卡未出现") }
        XCTAssertEqual(rows.compactMap { $0.card?["item_ref"] as? String }, ["ref-1", "ref-2"])
        XCTAssertEqual(fixture.routing.router.path.last?.id, search.id)
    }
}
