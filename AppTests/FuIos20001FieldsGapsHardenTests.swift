@testable import Couli
import CouliNetwork
import Foundation
import Wallet
import WalletCore
import XCTest

/// FU-IOS-20001-FIELDS-GAPS 资金评审 r1 的三条 S3（D10-3894）：
/// - S3-1：本页字段名的两份定义（`FieldErrorCue.realNameOrder` 管过滤与首错定位，`RealNameController.fieldName / fieldId` 管字段旁标红）
///   取值相等，防只改一处；
/// - S3-3：20001 的 fields 全是本页不认识的名字 → fieldErrors 为空、fieldErrorId 保持提交前的值（不产生定位不到的首错事件）；
/// - S3-2：成功后「不重放实名提交 / 不发提现」等观察窗再判（同 FuIos20001FieldsGapsTests 资金断言，多一段观察窗）。
/// 夹具同 RealnameFundsTestCase（真实 ApiClient + 本地假服务，生产接线）。类名带 Funds：不进 verify 的失败重试。
final class FuIos20001FieldsGapsHardenFundsTests: RealnameFundsTestCase {
    // MARK: - S3-1

    /// 过滤 / 首错定位用的字段集合与标红用的字段名是同一组（且没有重复项）。
    func testRealNameOrderMatchesControllerFieldNames() {
        let order = FieldErrorCue.realNameOrder
        XCTAssertEqual(Set(order), [RealNameController.fieldName, RealNameController.fieldId],
                       "FieldErrorCue.realNameOrder 与 RealNameController.fieldName / fieldId 不一致")
        XCTAssertEqual(order.count, Set(order).count, "realNameOrder 有重复项")
    }

    // MARK: - S3-3

    /// 新打开的页面：fields 全是不认识的名字 → fieldErrors 为空、fieldErrorId 等于提交前的值。
    func testUnknownOnlyKeepsFieldErrorIdAndClearsFieldErrors() async throws {
        scriptUnverifiedThenVerified()
        let first = try fieldsReply(["foo"])
        script.on("POST \(Self.path)", first, Self.success)
        let fixture = make()
        let page = try await openFromWithdraw(fixture)
        fill(page)
        let before = page.state.fieldErrorId
        submitWithConsent(page)
        await awaitPosts(1)
        await quietWindow(1.0)
        XCTAssertNotNil(page.state.error, "fields=[foo]：前提是已出通用错误条")
        XCTAssertEqual(page.state.fieldErrors, [], "fields=[foo]：不认识的名字不进 fieldErrors")
        XCTAssertEqual(page.state.fieldErrorId, before, "fields=[foo]：不产生定位不到的首错事件")
    }

    /// 先有一次本页字段的 20001（产生首错事件），表单不变再提交收到全是不认识的名字：上一次的标红清掉、fieldErrorId 仍是上一次的值。
    func testUnknownOnlyAfterKnownKeepsPreviousFieldErrorId() async throws {
        scriptUnverifiedThenVerified()
        let known = try fieldsReply([RealNameController.fieldName])
        let unknown = try fieldsReply(["body", "summary"])
        script.on("POST \(Self.path)", known, unknown, Self.success)
        let fixture = make()
        let page = try await submitOnce(fixture)
        XCTAssertEqual(page.state.fieldErrors, [RealNameController.fieldName], "前提：第 1 次标红姓名")
        let before = page.state.fieldErrorId
        XCTAssertGreaterThan(before, 0, "前提：第 1 次产生了首错事件")
        await waitUntil("第 1 次 20001 后没有恢复可提交") { page.submitEnabled }
        submitWithConsent(page)
        await awaitPosts(2)
        await quietWindow(1.0)
        let tag = "fields=[body,summary]"
        XCTAssertNotNil(page.state.error, "\(tag)：前提是已出通用错误条")
        XCTAssertEqual(page.state.fieldErrors, [], "\(tag)：不认识的名字不进 fieldErrors，上一次的标红清掉")
        XCTAssertEqual(page.state.fieldErrorId, before, "\(tag)：fieldErrorId 保持提交前的值")
    }

    // MARK: - S3-2

    /// 全是不认识的名字 → 表单不变再提交（新键、请求体一致）→ 成功：等观察窗后仍只 2 次实名提交、2 次同意记录，不发提现。
    func testNoReplayAfterSuccessWithQuietWindow() async throws {
        scriptUnverifiedThenVerified()
        let first = try fieldsReply(["foo"])
        script.on("POST \(Self.path)", first, Self.success)
        let fixture = make()
        let page = try await submitOnce(fixture)
        XCTAssertEqual(realnamePosts.count, 1, "不自动重发")
        XCTAssertFalse(fixture.wallet.realnameVerified(), "20001 不按已实名")
        XCTAssertTrue(posts.isEmpty, "20001 后不发提现")
        await waitUntil("20001 后没有恢复可提交") { page.submitEnabled }
        submitWithConsent(page)
        await awaitPosts(2)
        let sent = realnamePosts
        guard sent.count >= 2 else { return }
        XCTAssertTrue(sent[0].body == sent[1].body, "表单未改，请求体一致（不打印）")
        XCTAssertNotNil(key(sent[0]), "首次提交带幂等键")
        XCTAssertNotEqual(key(sent[0]), key(sent[1]), "20001 结束本次键，再提交用新键")
        await waitUntil("再提交成功后没有按已实名") { fixture.wallet.realnameVerified() }
        await quietWindow(1.0)
        XCTAssertEqual(realnamePosts.count, 2, "观察窗内成功后不重放实名提交")
        XCTAssertEqual(consentPosts.count, 2, "观察窗内不再记同意")
        XCTAssertTrue(posts.isEmpty, "观察窗内实名成功不发提现")
        XCTAssertNotEqual(fixture.router.path.last?.route, WalletRoutes.realName, "成功后出栈")
    }

    // MARK: - 辅助

    /// 20001 + data.fields 的回答。
    private func fieldsReply(_ fields: [String]) throws -> WalletStubProtocol.Reply {
        let encoded = try JSONSerialization.data(withJSONObject: ["fields": fields], options: [.sortedKeys])
        let data = try XCTUnwrap(String(bytes: encoded, encoding: .utf8))
        return .envelope(code: 20001, data: data, headers: [:])
    }
}
