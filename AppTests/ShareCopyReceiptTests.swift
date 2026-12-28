@testable import Couli
import CouliNetwork
import DesignSystem
import Foundation
@testable import Product
import Trade
import XCTest

/// AC-S1-132。只让真实分享执行器处理内存里的 createShare 回包，写入和打开应用均为记录替身。
private final class ReceiptMaterialsAPI: TradeApi {
    private let response: ApiResult

    init(failure: ApiResult) {
        response = failure
    }

    init(code: String?, link: String) throws {
        let fixed = code.map { "复制 \($0) 打开淘宝" } ?? "下单链接 \(link)"
        let parts = ["title": "小样", code == nil ? "link_line" : "tpwd_line": fixed]
        let copy: [String: Any] = [
            "parts": parts, "include_default": ["title"], "default_text": "小样\n\(fixed)\n以平台为准",
        ]
        var result: [String: Any] = [
            "link_id": "local", "share_url": link, "copy": copy,
            "est_promo": ["rebate_min_fen": 123, "rebate_max_fen": 456, "rebate_basis": "normal"],
        ]
        result["tpwd"] = code
        let data = try JSONSerialization.data(withJSONObject: result)
        response = .success(data: data, traceId: "local", idempotencyKey: nil)
    }

    func send(_ call: ApiCall, isValid: @escaping @Sendable () -> Bool) async -> ApiResult {
        await send(call, isValid: isValid, expected: nil)
    }

    func send(_ call: ApiCall, isValid _: @escaping @Sendable () -> Bool,
              expected _: RequestOwnership?) async -> ApiResult {
        XCTAssertEqual(call.operationId, ShareOperations.createShare)
        return response
    }
}

@MainActor
final class ShareCopyReceiptTests: XCTestCase {
    private let code = "￥本地样例￥"
    private let link = "https://s.example.invalid/local"
    private let full = "小样\n复制 ￥本地样例￥ 打开淘宝\n以平台为准"
    private var owner = RequestOwnership(account: "user-a", generation: 1, epoch: 0)
    private var events: [ShareInteraction] = []
    private var writes: [String] = []
    private var opens = 0

    private func ready(_ status: ShareWechatStatus? = .installed, taobao: Bool = true) async throws
        -> ProductSharePageConfig {
        let api = try ReceiptMaterialsAPI(code: taobao ? code : nil, link: link)
        let controller = ShareController(
            request: .init(platform: taobao ? "taobao" : "jd", productKey: taobao ? "tb:sample" : "jd:sample"),
            api: api, images: ShareImageStore(fetch: { _ in Data() }, decode: { _ in nil }),
            ownershipNow: { self.owner }
        )
        controller.onInteraction = { self.events.append($0) }
        let page = ProductSharePageConfig(controller: controller, texts: AppShareTexts(), product: nil)
        if let status {
            page.wechatStatus = { status }
        }
        page.onCopy = {
            self.writes.append($0)
            return true
        }
        page.onOpenWechat = {
            self.opens += 1
            return true
        }
        controller.start()
        await waitUntil("本地分享物料生成失败") { controller.phase != .generating }
        XCTAssertTrue(controller.canAct)
        XCTAssertNil(page.copyReceipt)
        return page
    }

    func testUnavailableTaobaoCodeNeverCopiesSourceOrOffersWechat() async {
        let data = Data(#"{"reason":"not_launched","platform":"taobao"}"#.utf8)
        let api = ReceiptMaterialsAPI(failure: .failure(
            code: 50301, msg: "", data: data, traceId: "local",
            effect: ErrorEffect(code: 50301, kind: .toast), idempotencyKey: nil
        ))
        let controller = ShareController(
            request: .init(platform: "taobao", productKey: "tb:sample", sourceLinkId: "source"),
            api: api, images: ShareImageStore(fetch: { _ in Data() }, decode: { _ in nil })
        )
        defer { controller.leave() }
        controller.onInteraction = { self.events.append($0) }
        let page = ProductSharePageConfig(controller: controller, texts: AppShareTexts(), product: ["url": link])
        page.wechatStatus = { .installed }
        page.onCopy = {
            self.writes.append($0)
            return true
        }
        controller.start()
        await waitUntil("等待淘宝口令生成错误") { controller.phase != .generating }
        XCTAssertEqual(controller.phase, .failed(.unavailable(code: 50301, reason: "not_launched")))
        page.copy(fullText: true)
        page.copy(fullText: false)
        XCTAssertTrue(writes.isEmpty)
        XCTAssertNil(page.copyReceipt)
        XCTAssertEqual(events, [.generated(success: false)])
    }

    func testDefaultConfigurationShowsNeutralConfirmationWithoutOfferingWechat() async throws {
        let page = try await ready(nil)
        defer { page.controller.leave() }
        guard case .disabled = page.wechatStatus() else { return XCTFail("未配置时不应探测微信") }
        page.copy(fullText: true)
        let receipt = try XCTUnwrap(page.copyReceipt)
        XCTAssertEqual(receipt.messageKey, "share.copy.confirmed")
        let message = AppShareTexts().text(receipt.messageKey)
        XCTAssertFalse(message.isEmpty)
        XCTAssertFalse(message.contains("微信"))
        XCTAssertFalse(receipt.offersWechat)
        XCTAssertEqual(receipt.text, full)
        page.wechatStatus = { .installed }
        page.openWechat(receipt.id)
        XCTAssertEqual(opens, 0)
        XCTAssertEqual(writes, [full])
        XCTAssertEqual(events, [.generated(success: true), .copied(.fullText)])
    }

    func testNotInstalledOffersNoOpenAndJdCopiesOnlyTheGeneratedLink() async throws {
        let page = try await ready(.notInstalled, taobao: false)
        defer { page.controller.leave() }
        page.copy(fullText: false)
        let receipt = try XCTUnwrap(page.copyReceipt)
        XCTAssertEqual(receipt.messageKey, "share.wechat_unavailable")
        XCTAssertFalse(receipt.offersWechat)
        XCTAssertEqual(receipt.text, link)
        page.wechatStatus = { .installed }
        page.openWechat(receipt.id)
        XCTAssertEqual(opens, 0)
        XCTAssertEqual(writes, [link])
        XCTAssertEqual(events, [.generated(success: true), .copied(.linkOnly)])
    }

    func testFullTextThenCodeDisplaysEachWrittenValueAndOnlyExplicitlyOpensOnce() async throws {
        let page = try await ready()
        defer { page.controller.leave() }
        page.copy(fullText: true)
        let first = try XCTUnwrap(page.copyReceipt)
        XCTAssertEqual(first.text, full)
        XCTAssertEqual(first.messageKey, "share.copied")
        XCTAssertTrue(first.offersWechat)
        page.copy(fullText: false)
        let next = try XCTUnwrap(page.copyReceipt)
        XCTAssertNotEqual(first.id, next.id)
        XCTAssertEqual(next.text, code)
        XCTAssertTrue(next.offersWechat)
        page.openWechat(first.id)
        page.dismissCopy(first.id)
        XCTAssertEqual(page.copyReceipt?.id, next.id)
        XCTAssertEqual(opens, 0)
        page.openWechat(next.id)
        page.openWechat(next.id)
        XCTAssertEqual(opens, 1)
        XCTAssertNil(page.copyReceipt)
        XCTAssertNil(page.controller.handoff)
        XCTAssertEqual(writes, [full, code])
        XCTAssertEqual(events, [.generated(success: true), .copied(.fullText), .copied(.tpwdOnly)])
    }

    func testUnknownAllowsOneAttemptAndFailureIsNotReportedAsDelivery() async throws {
        let page = try await ready(.unknown)
        defer { page.controller.leave() }
        page.copy(fullText: false)
        let receipt = try XCTUnwrap(page.copyReceipt)
        XCTAssertEqual(receipt.messageKey, "share.copied")
        XCTAssertTrue(receipt.offersWechat)
        XCTAssertEqual(opens, 0)
        page.onOpenWechat = { [weak page] in
            self.opens += 1
            if self.opens == 1 {
                page?.openWechat(receipt.id)
            }
            return false
        }
        page.openWechat(receipt.id)
        page.openWechat(receipt.id)
        XCTAssertNil(page.copyReceipt)
        XCTAssertEqual(opens, 1)
        XCTAssertEqual(writes, [code])
        XCTAssertEqual(events, [.generated(success: true), .copied(.tpwdOnly)])
        try assertFailure(page, key: "share.wechat_open_failed")
    }

    private func assertFailure(_ page: ProductSharePageConfig, key: String) throws {
        let toast = try XCTUnwrap(page.toast)
        XCTAssertFalse(toast.text.isEmpty)
        XCTAssertEqual(toast.text, AppShareTexts().text(key))
        XCTAssertNotEqual(toast.icon, .success)
    }

    func testFailedWriteCreatesNoReceiptAndCannotOpenOrReportACopy() async throws {
        let page = try await ready()
        defer { page.controller.leave() }
        page.onCopy = { [weak page] value in
            XCTAssertNil(page?.copyReceipt)
            self.writes.append(value)
            return false
        }
        page.copy(fullText: true)
        XCTAssertNil(page.copyReceipt)
        try assertFailure(page, key: "share.copy.failed")
        XCTAssertEqual(opens, 0)
        XCTAssertEqual(writes, [full])
        XCTAssertEqual(events, [.generated(success: true)])
    }
}

extension ShareCopyReceiptTests {
    func testDismissedOrInvalidatedReceiptCannotBeReusedEvenForIdenticalCopies() async throws {
        let page = try await ready()
        defer { page.controller.leave() }
        page.copy(fullText: false)
        let first = try XCTUnwrap(page.copyReceipt)
        page.dismissCopy(first.id)
        XCTAssertNil(page.copyReceipt)
        page.openWechat(first.id)
        page.copy(fullText: false)
        let next = try XCTUnwrap(page.copyReceipt)
        XCTAssertNotEqual(first.id, next.id)
        page.dismissCopy(first.id)
        page.openWechat(first.id)
        XCTAssertEqual(page.copyReceipt?.id, next.id)
        page.invalidateCopy()
        XCTAssertNil(page.copyReceipt)
        page.openWechat(next.id)
        XCTAssertEqual(opens, 0)
        XCTAssertEqual(writes, [code, code])
        XCTAssertEqual(events, [.generated(success: true), .copied(.tpwdOnly), .copied(.tpwdOnly)])
    }

    func testWechatAvailabilityIsRecheckedAndLosingItConsumesTheAction() async throws {
        let page = try await ready()
        defer { page.controller.leave() }
        for unavailable in [ShareWechatStatus.notInstalled, .disabled] {
            page.wechatStatus = { .installed }
            page.copy(fullText: false)
            let receipt = try XCTUnwrap(page.copyReceipt)
            XCTAssertTrue(receipt.offersWechat)
            page.wechatStatus = { unavailable }
            page.openWechat(receipt.id)
            page.wechatStatus = { .installed }
            page.openWechat(receipt.id)
            XCTAssertEqual(opens, 0)
        }
        XCTAssertEqual(writes, [code, code])
        XCTAssertEqual(events, [.generated(success: true), .copied(.tpwdOnly), .copied(.tpwdOnly)])
    }

    func testRouteLossInsideWriterNeverDisplaysContentAndBlocksFurtherWrites() async throws {
        let page = try await ready()
        defer { page.controller.leave() }
        page.onCopy = { [weak page] value in
            self.writes.append(value)
            page?.copyContextCurrent = { false }
            return true
        }
        page.copy(fullText: true)
        XCTAssertNil(page.copyReceipt)
        page.copy(fullText: false)
        XCTAssertEqual(writes, [full])
        XCTAssertNil(page.copyReceipt)
        XCTAssertEqual(opens, 0)
    }

    func testContextLostAtOpenCannotResumeAfterReturn() async throws {
        let page = try await ready()
        defer { page.controller.leave() }
        page.copy(fullText: false)
        let receipt = try XCTUnwrap(page.copyReceipt)
        page.copyContextCurrent = { false }
        page.openWechat(receipt.id)
        page.copyContextCurrent = { true }
        page.openWechat(receipt.id)
        XCTAssertEqual(opens, 0)
        XCTAssertEqual(writes, [code])
        XCTAssertNil(page.copyReceipt)
    }

    func testAccountOrSessionReplacementBlocksOpenAndNewWrites() async throws {
        for account in ["user-b", "user-a"] {
            owner = RequestOwnership(account: "user-a", generation: 1, epoch: 0)
            let page = try await ready()
            defer { page.controller.leave() }
            page.copy(fullText: false)
            let receipt = try XCTUnwrap(page.copyReceipt)
            owner = RequestOwnership(account: account, generation: 2, epoch: 0)
            XCTAssertFalse(page.controller.sessionCurrent)
            page.openWechat(receipt.id)
            page.copy(fullText: true)
            XCTAssertNil(page.copyReceipt)
        }
        XCTAssertEqual(opens, 0)
        XCTAssertEqual(writes, [code, code])
        XCTAssertEqual(
            events,
            [.generated(success: true), .copied(.tpwdOnly), .generated(success: true), .copied(.tpwdOnly)]
        )
    }

    func testDepartureOrProductStopDiscardsDisplayedContent() async throws {
        for stopped in [false, true] {
            let page = try await ready()
            page.copy(fullText: true)
            let receipt = try XCTUnwrap(page.copyReceipt)
            if stopped {
                page.controller.stopSharing(code: 30148)
            } else {
                page.controller.leave()
            }
            page.openWechat(receipt.id)
            XCTAssertNil(page.copyReceipt)
            XCTAssertEqual(opens, 0)
        }
        XCTAssertEqual(writes, [full, full])
    }

    func testEditingBlocksCopyAndExistingActionsEvenAfterCancellingEdit() async throws {
        let page = try await ready()
        defer { page.controller.leave() }
        page.copy(fullText: true)
        let receipt = try XCTUnwrap(page.copyReceipt)
        page.controller.beginEdit()
        page.openWechat(receipt.id)
        page.copy(fullText: false)
        page.controller.cancelEdit()
        page.openWechat(receipt.id)
        XCTAssertNil(page.copyReceipt)
        XCTAssertEqual(opens, 0)
        XCTAssertEqual(writes, [full])
        XCTAssertEqual(events, [.generated(success: true), .copied(.fullText), .cancelled(.edit)])
    }

    func testChangedDraftCannotOpenOldCopyButFreshCopyUsesCurrentContent() async throws {
        let page = try await ready()
        defer { page.controller.leave() }
        page.copy(fullText: true)
        let receipt = try XCTUnwrap(page.copyReceipt)
        page.controller.requestToggle(.title)
        let changed = "复制 ￥本地样例￥ 打开淘宝\n以平台为准"
        XCTAssertEqual(page.controller.text, changed)
        page.openWechat(receipt.id)
        XCTAssertEqual(opens, 0)
        page.copy(fullText: true)
        let next = try XCTUnwrap(page.copyReceipt)
        XCTAssertEqual(next.text, changed)
        page.openWechat(next.id)
        XCTAssertEqual(opens, 1)
        XCTAssertEqual(writes, [full, changed])
        XCTAssertEqual(events, [.generated(success: true), .copied(.fullText), .copied(.fullText)])
    }

    func testTextOnlyHandoffOrAlbumSaveExcludesCopyAndStaleOpen() async throws {
        for saving in [false, true] {
            let page = try await ready()
            let controller = page.controller
            defer { controller.leave() }
            page.copy(fullText: true)
            let receipt = try XCTUnwrap(page.copyReceipt)
            if saving {
                controller.album.save = { _, _ in ShareImageReport([.saved]) }
                controller.album.start([Data([1])], single: true, isCurrent: { true }, notify: { _, _ in })
                XCTAssertTrue(controller.album.saving)
            } else {
                XCTAssertTrue(controller.startHandoff())
                XCTAssertTrue(try XCTUnwrap(controller.handoff).files.isEmpty)
            }
            page.openWechat(receipt.id)
            page.copy(fullText: false)
            XCTAssertNil(page.copyReceipt)
            XCTAssertEqual(opens, 0)
        }
        XCTAssertEqual(writes, [full, full])
        XCTAssertEqual(
            events,
            [.generated(success: true), .copied(.fullText), .generated(success: true), .copied(.fullText)]
        )
    }
}
