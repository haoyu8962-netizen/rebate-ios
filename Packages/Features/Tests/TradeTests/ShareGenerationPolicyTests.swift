import CouliNetwork
import Foundation
@testable import Trade
import XCTest

/// ProductShare 的失败出口与购买不同。未完成授权、暂时不能授权、返利被停用都不是普通生成重试。
@MainActor
final class ShareGenerationPolicyTests: XCTestCase {
    private let owner = ShareEditorSession()
    private let api = FakeTradeApi()
    private let source = "0199a3b4-5c6d-7e8f-9a0b-1c2d3e4f5a70"

    private func makePage(pdd: Bool = false) -> ShareController {
        ShareController(
            request: .init(platform: pdd ? "pdd" : "taobao", productKey: pdd ? "pdd:milk" : "tb:milk",
                           itemRef: "ref-A", sourceLinkId: source),
            api: api,
            images: ShareImageStore(fetch: { _ in
                XCTFail("失败结果不应下载分享图片")
                return Data()
            }, decode: { _ in nil }),
            ownershipNow: { [owner] in owner.owner }
        )
    }

    private func fail(_ page: ShareController, with result: ApiResult) async {
        let before = api.calls.count
        api.auto = { _ in result }
        page.start()
        await eventually { page.phase != .generating }
        XCTAssertEqual(api.calls.count, before + 1)
        XCTAssertEqual(api.calls.last?.operationId, ShareOperations.createShare)
        XCTAssertNil(page.materials)
        XCTAssertNil(page.recipientPreview)
        XCTAssertEqual(page.code, "")
        XCTAssertFalse(page.canAct)
        XCTAssertFalse(page.startHandoff())
    }

    private func assertNoRetry(_ page: ShareController, file: StaticString = #filePath, line: UInt = #line) async {
        let phase = page.phase
        let calls = api.calls
        let key = page.idempotencyKey
        page.retry()
        page.start()
        await settle()
        XCTAssertEqual(api.calls, calls, file: file, line: line)
        XCTAssertEqual(page.phase, phase, file: file, line: line)
        XCTAssertEqual(page.idempotencyKey, key, file: file, line: line)
        XCTAssertNil(page.recipient, file: file, line: line)
    }

    func testAuthRequiredCannotReplayBeforeServerConfirmation() async {
        let taobao: TradeObject = [
            "auth_url": "https://oauth.example.invalid/authorize?state=st1",
            "state": "st1", "auth_methods": ["web_code"],
        ]
        let pdd: TradeObject = ["auth_jump": [
            "primary": ["type": "universal_link", "value": "https://auth.example.invalid/pdd"],
            "fallbacks": [], "expire_at": TradeFixtures.future(),
        ]]
        // 30102 是页面规格与通用错误表的兼容分支，当前 createShare.x-error-codes 只列了 30101、30111。
        for code in [30101, 30102, 30111] {
            let page = makePage(pdd: code == 30111)
            defer { page.leave() }
            await fail(page, with: TradeFixtures.fail(code, code == 30111 ? pdd : taobao))
            XCTAssertEqual(page.phase, .failed(.authRequired(code: code)))
            await assertNoRetry(page)
        }
    }

    func testUnavailableAuthorizationNeverStartsOrdinaryRetryOrAnAuthorization() async {
        for code in [30101, 30102] {
            let page = makePage()
            defer { page.leave() }
            await fail(page, with: TradeFixtures.fail(code, ["reason": "auth_unavailable"]))
            guard case .failed = page.phase else { return XCTFail("只允许告知暂不可用") }
            if case .failed(.authRequired) = page.phase {
                XCTFail("站长授权不可用时不应交给用户去授权")
            }
            await assertNoRetry(page)
        }
    }

    func testBlockedAndMinorRefusalsCannotGenerateOrExposeMaterials() async {
        for code in [30153, 30413] {
            let page = makePage()
            defer { page.leave() }
            var minorCount = 0
            page.onMinor = { minorCount += 1 }
            let reason = code == 30413 ? "self_minor" : nil
            await fail(page, with: TradeFixtures.fail(code, reason.map { ["reason": $0] } ?? [:]))
            XCTAssertEqual(page.phase, .failed(.refused(code: code, reason: reason)))
            await assertNoRetry(page)
            XCTAssertEqual(minorCount, code == 30413 ? 1 : 0)
            XCTAssertTrue(page.images.states.isEmpty)
        }
    }

    func testAnOwnershipRejectionCannotRenewTheKeyAndRebindToTheNextAccount() async {
        for reason in [LocalRejectReason.accountMismatch, LocalRejectReason.sessionChanged] {
            let page = makePage()
            defer { page.leave() }
            await fail(page, with: .localReject(reason: reason))
            XCTAssertEqual(page.phase, .sessionChanged)
            let count = api.calls.count
            owner.owner = RequestOwnership(account: "B", generation: 2, epoch: 0)
            page.retry()
            await settle()
            XCTAssertEqual(api.calls.count, count)
            XCTAssertEqual(page.phase, .sessionChanged)
            owner.owner = RequestOwnership(account: "A", generation: 1, epoch: 0)
        }
    }

    func testOrdinaryRetryReusesOriginalBytesKeyAndOwnershipAndReenteringGetsNewKey() async throws {
        for result in [
            TradeFixtures.fail(50303),
            ApiResult.transportFailure(kind: "disconnect", httpStatus: nil, idempotencyKey: nil,
                                       pendingKeyUnknown: false),
        ] {
            let page = makePage()
            defer { page.leave() }
            let before = api.calls.count
            await fail(page, with: result)
            let first = try XCTUnwrap(api.calls.last)
            let key = try XCTUnwrap(first.idempotencyKey)
            XCTAssertFalse(key.isEmpty)
            XCTAssertEqual(TradeFixtures.body(first) as? [String: String], [
                "platform": "taobao", "product_key": "tb:milk", "item_ref": "ref-A", "source_link_id": source,
            ])
            page.retry()
            page.retry()
            await eventually { page.phase != .generating }
            XCTAssertEqual(api.calls.count, before + 2)
            XCTAssertEqual(api.calls.last?.body, first.body)
            XCTAssertEqual(api.calls.last?.idempotencyKey, key)
            XCTAssertEqual(Array(api.expected(ShareOperations.createShare).suffix(2)), [owner.owner, owner.owner])
            page.leave()
            let reopened = makePage()
            defer { reopened.leave() }
            await fail(reopened, with: result)
            XCTAssertNotEqual(try XCTUnwrap(api.calls.last?.idempotencyKey), key)
            XCTAssertEqual(api.calls.last?.body, first.body)
        }
    }
}
