import CouliNetwork
import Foundation
import ProductSearch
import XCTest

/// 商品反馈的请求体与表单（F-PROD-15、BR-ID-02、BR-ID-30、AC-S1-186）。
@MainActor
final class ProductFeedbackControllerTests: XCTestCase {
    private let api = FeedbackApi()
    private let clock = SearchClock()
    private var allowed = true

    override func tearDown() async throws {
        // 每个用例都核对：发出的请求体合契约；同一个幂等键不配两份请求体（否则服务端 20901）
        var bodies: [String: NSDictionary] = [:]
        for item in api.sent {
            assertFeedbackContract(item.call)
            let key = item.call.idempotencyKey ?? ""
            let body = FeedbackFixtures.object(item.call.body) as NSDictionary
            if let earlier = bodies[key] {
                XCTAssertEqual(earlier, body, "同键不同请求体")
            }
            bodies[key] = body
        }
        api.drain()
    }

    private func subject(platform: String = "taobao") -> ProductFeedbackController {
        ProductFeedbackController(
            api: api, platform: platform, productKey: FeedbackFixtures.productKey,
            expected: RequestOwnership(account: nil, generation: 3, epoch: 5),
            clock: { [clock] in clock.now }, canSubmit: { [weak self] in self?.allowed == true }
        )
    }

    private func editing(_ changes: [String: String?] = [:]) -> ProductFeedbackController {
        let model = subject()
        model.open(FeedbackFixtures.product(changes))
        model.select(.price)
        return model
    }

    private func submit(_ model: ProductFeedbackController, count: Int) async {
        model.submit()
        await eventually { self.api.sent.count == count }
    }

    private func body(_ index: Int = 0) -> [String: Any] {
        FeedbackFixtures.object(api.sent[index].call.body)
    }

    private func key(_ index: Int) -> String? {
        api.sent[index].call.idempotencyKey
    }

    private func failedCode(_ model: ProductFeedbackController) -> Int? {
        guard case let .failed(error) = model.state else { return nil }
        return error.code
    }

    // MARK: - 请求体

    func testBodyCarriesExactlyTheDisplayedQuoteReasonAndNote() async {
        let model = subject()
        XCTAssertEqual(model.state, .idle)
        XCTAssertTrue(model.canOpen(FeedbackFixtures.product()))
        model.open(FeedbackFixtures.product())
        XCTAssertEqual(model.state, .editing)
        model.select(.rebate)
        model.setNote("返利少了 rebate")
        XCTAssertTrue(api.sent.isEmpty, "打开和填写都不发请求")
        await submit(model, count: 1)
        XCTAssertEqual(model.state, .submitting)
        let call = api.sent[0].call
        XCTAssertEqual(call.pathParams, ["product_key": FeedbackFixtures.productKey])
        XCTAssertNil(call.query)
        XCTAssertNil(call.stepUpToken)
        XCTAssertFalse(call.summary.contains("返利少了"), "说明只放请求体")
        XCTAssertEqual(body() as NSDictionary, [
            "platform": "taobao", "item_ref": "ref+/=.签名", "link_id": "link-1", "shown_final_price_fen": 2990,
            "shown_rebate_fen": 269, "quoted_at": FeedbackFixtures.quotedAt, "reason": "rebate", "note": "返利少了 rebate",
        ] as NSDictionary)
        api.answer(0, with: FeedbackFixtures.success)
        await eventually { model.state == .sent }
    }

    func testEachReasonMapsToItsContractValue() async {
        let cases: [(ProductFeedbackReason, String)] = [
            (.price, "price"), (.rebate, "rebate"), (.info, "info"), (.other, "other"),
        ]
        for (index, item) in cases.enumerated() {
            let model = subject()
            model.open(FeedbackFixtures.product())
            model.select(item.0)
            XCTAssertEqual(model.reason, item.0)
            await submit(model, count: index + 1)
            XCTAssertEqual(body(index)["reason"] as? String, item.1)
        }
    }

    func testHiddenRebateIsExplicitNullAndNeverZero() async {
        let hidden: [[String: String?]] = [
            ["rebate_min_fen": "null", "rebate_max_fen": "null", "rebate_basis": "\"login_required\""],
            ["rebate_min_fen": nil, "rebate_max_fen": nil, "rebate_basis": "\"login_required\""],
        ]
        for (index, changes) in hidden.enumerated() {
            await submit(editing(changes), count: index + 1)
            XCTAssertTrue(body(index)["shown_rebate_fen"] is NSNull, "字段必填，没显示返利时为 null")
        }
    }

    func testAbsentItemRefAndEmptyNoteAreNotInvented() async {
        let absent: [[String: String?]] = [["item_ref": "null"], ["item_ref": nil]]
        for (index, changes) in absent.enumerated() {
            await submit(editing(changes), count: index + 1)
            XCTAssertNil(body(index)["item_ref"], "可省略但不可为 null")
            let note = body(index)["note"]
            XCTAssertTrue(note == nil || note is NSNull, "没填说明时省略或为 null")
        }
    }

    func testCannotOpenWithoutACompleteQuoteForThisProduct() {
        let broken: [[String: String?]] = [
            ["link_id": nil], ["link_id": "null"], ["link_id": "\"\""], ["link_id": "7"],
            ["final_price_fen": nil], ["final_price_fen": "null"], ["final_price_fen": "true"],
            ["final_price_fen": "29.5"], ["final_price_fen": "\"2990\""], ["final_price_fen": "-1"],
            ["quoted_at": nil], ["quoted_at": "null"], ["quoted_at": "\"\""],
            ["product_key": "\"tb:other\""], ["platform": "\"jd\""],
        ]
        for changes in broken {
            let model = subject()
            let product = FeedbackFixtures.product(changes)
            XCTAssertFalse(model.canOpen(product), "\(changes)")
            model.open(product)
            model.select(.price)
            model.submit()
            XCTAssertEqual(model.state, .idle, "\(changes)")
        }
        XCTAssertTrue(api.sent.isEmpty)
    }

    // MARK: - 原因与说明

    func testReasonIsRequiredAndHasNoDefault() async {
        let model = subject()
        model.open(FeedbackFixtures.product())
        model.setNote("只有说明")
        XCTAssertNil(model.reason)
        XCTAssertFalse(model.canSubmit)
        model.submit()
        await settle()
        XCTAssertTrue(api.sent.isEmpty)
        XCTAssertEqual(model.state, .editing)
        model.select(.info)
        XCTAssertTrue(model.canSubmit)
        model.select(.other)
        XCTAssertEqual(model.reason, .other, "单选，后选的生效")
    }

    func testNoteStopsAtOneHundredMixedCharacters() async {
        let full = String(repeating: "价a", count: 50)
        let model = editing()
        XCTAssertEqual(model.noteCount, 0)
        model.setNote(String(full.dropLast()))
        XCTAssertEqual(model.noteCount, 99)
        model.setNote(full)
        XCTAssertEqual(model.note, full)
        XCTAssertEqual(model.noteCount, 100)
        model.setNote(full + "多")
        XCTAssertEqual(model.note, full, "第 101 字不进入")
        XCTAssertEqual(model.noteCount, 100)
        await submit(model, count: 1)
        XCTAssertEqual(body()["note"] as? String, full)
    }

    func testEmojiNeverPushesNoteOverTheContractLimit() async {
        let model = editing()
        // 一个家庭表情占 5 个码点；契约 maxLength 按码点计，长度由 tearDown 的契约检查核对
        model.setNote(String(repeating: "👨‍👩‍👧", count: 60))
        XCTAssertLessThanOrEqual(model.noteCount, 100)
        await submit(model, count: 1)
        XCTAssertEqual(body()["note"] as? String, model.note, "发出的就是输入框里的")
    }

    // MARK: - 重复点击与幂等

    func testRepeatedTapsSendOnceAndSentIsFinal() async {
        let model = editing()
        for _ in 0..<3 {
            model.submit()
        }
        XCTAssertFalse(model.canSubmit)
        await eventually { !self.api.sent.isEmpty }
        model.submit()
        await settle()
        XCTAssertEqual(api.sent.count, 1)
        api.answer(0, with: FeedbackFixtures.success)
        await eventually { model.state == .sent }
        model.submit()
        await settle()
        XCTAssertEqual(api.sent.count, 1)
        XCTAssertFalse(model.canSubmit)
    }

    func testUnknownResultKeepsTheFormAndReusesTheKey() async {
        let model = editing()
        model.setNote("原说明")
        for (index, item) in [("timeout", "state.timeout"), ("disconnect", "net.unavailable")].enumerated() {
            await submit(model, count: index + 1)
            api.answer(index, with: FeedbackFixtures.transport(item.0))
            await eventually { model.state != .submitting }
            guard case let .failed(error) = model.state else { return XCTFail("半屏留在失败态") }
            XCTAssertEqual(error.textKey, item.1)
            XCTAssertEqual(model.reason, .price)
            XCTAssertEqual(model.note, "原说明")
            XCTAssertTrue(model.canSubmit)
        }
        await settle()
        XCTAssertEqual(api.sent.count, 2, "只由用户重试")
        await submit(model, count: 3)
        XCTAssertEqual(Set([key(0), key(1), key(2)]).count, 1, "内容没变，沿用原键")
        api.answer(2, with: FeedbackFixtures.success)
        await eventually { model.state == .sent }
    }

    func testChangedContentUsesANewKey() async {
        let model = editing()
        model.setNote("甲")
        await submit(model, count: 1)
        api.answer(0, with: FeedbackFixtures.transport("timeout"))
        await eventually { model.state != .submitting }
        model.setNote("乙")
        await submit(model, count: 2)
        api.answer(1, with: FeedbackFixtures.transport("timeout"))
        await eventually { model.state != .submitting }
        model.select(.info)
        await submit(model, count: 3)
        XCTAssertEqual(Set([key(0), key(1), key(2)]).count, 3, "改说明、改原因都换键")
        XCTAssertEqual(body(2)["note"] as? String, "乙")
        XCTAssertEqual(body(2)["reason"] as? String, "info")
    }

    func testKeyConflictAndANewReportAfterSuccessUseANewKey() async {
        let model = editing()
        await submit(model, count: 1)
        api.answer(0, with: FeedbackFixtures.failure(20901))
        await eventually { self.failedCode(model) == 20901 }
        await submit(model, count: 2)
        XCTAssertNotEqual(key(0), key(1), "20901 要换键重提")
        api.answer(1, with: FeedbackFixtures.success)
        await eventually { model.state == .sent }
        model.close()
        model.open(FeedbackFixtures.product())
        XCTAssertEqual(model.state, .editing)
        XCTAssertNil(model.reason)
        model.select(.price)
        await submit(model, count: 3)
        XCTAssertNotEqual(key(1), key(2), "上一条已成功，再反馈是新的一条")
    }
}

// MARK: - 服务端拒绝

extension ProductFeedbackControllerTests {
    func testBusinessErrorsKeepTheFormAndCanRecover() async {
        let model = editing()
        model.setNote("保留")
        let codes = [30144, 30145, 20001, 50001]
        for (index, code) in codes.enumerated() {
            await submit(model, count: index + 1)
            api.answer(index, with: FeedbackFixtures.failure(code, kind: code == 50001 ? .genericError : .toast))
            await eventually { self.failedCode(model) == code }
            guard case let .failed(error) = model.state else { return XCTFail("缺失败态") }
            XCTAssertEqual(error.traceId, SearchFixtures.trace)
            XCTAssertEqual(model.reason, .price)
            XCTAssertEqual(model.note, "保留")
            XCTAssertFalse(model.retryBlocked)
            await settle()
            XCTAssertEqual(api.sent.count, index + 1, "不自动重发")
        }
        await submit(model, count: codes.count + 1)
        api.answer(codes.count, with: FeedbackFixtures.success)
        await eventually { model.state == .sent }
    }

    func testRateLimitBlocksUntilExpiryEvenAfterEditingOrReopening() async {
        let model = editing()
        await submit(model, count: 1)
        api.answer(0, with: FeedbackFixtures.failure(42901, kind: .disableButton, disableMillis: 200))
        await eventually { model.retryBlocked }
        XCTAssertEqual(failedCode(model), 42901)
        XCTAssertEqual(model.reason, .price)
        XCTAssertFalse(model.canSubmit)
        model.setNote("改字不解除限流")
        model.submit()
        model.close()
        model.open(FeedbackFixtures.product())
        model.select(.price)
        XCTAssertFalse(model.canSubmit, "关掉再开不绕过限流")
        model.submit()
        await settle()
        XCTAssertEqual(api.sent.count, 1)
        // 判定按注入的时钟，不推进就一直禁用
        clock.advance(201)
        await eventually { !model.retryBlocked && model.canSubmit }
        await submit(model, count: 2)
        api.answer(1, with: FeedbackFixtures.success)
        await eventually { model.state == .sent }
    }

    func testRateLimitWithoutRetryAfterLastsFiveSeconds() async {
        let model = editing()
        await submit(model, count: 1)
        api.answer(0, with: FeedbackFixtures.failure(42901, kind: .disableButton))
        await eventually { model.retryBlocked }
        clock.advance(4999)
        model.submit()
        await settle()
        XCTAssertEqual(api.sent.count, 1)
        XCTAssertFalse(model.canSubmit)
    }
}
