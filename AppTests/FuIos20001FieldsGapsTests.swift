@testable import Couli
import CouliNetwork
import Foundation
import Wallet
import WalletCore
import XCTest

/// FU-IOS-20001-FIELDS-GAPS（D10-3894）：实名提交收到 20001 时按 fields 分流。fields 里没有本页认识的字段（或为空）→ 页内通用错误条；
/// 有认识的 → 照旧字段标红、不出错误条（混有不认识的也一样）。本页认识的字段取 `FieldErrorCue.realNameOrder`（与视图
/// IdentityScreens 的字段定位同源）。资金事实不变（照 RealnameFundsOutcomeTests / RealnameFundsKeyTests 的写法）：观察窗内只发 1 次
/// 实名提交、只记 1 次同意、不按已实名、不出栈、不锁当日、不进禁用期、不发提现；20001 结束本次键，表单不变再提交用新键、请求体一致。
/// 夹具同 RealnameFundsTestCase（真实 ApiClient + 本地假服务，生产接线）。类名带 Funds：不进 verify 的失败重试。
final class FuIos20001FieldsGapsFundsTests: RealnameFundsTestCase {
    /// 页内通用错误条的文案键（与 specs/realname-submit-vectors.json e20001_no_fields 的 textKey 同一个）。
    private static let genericKey = "error.20001"

    /// 本页认识的字段（表单顺序：姓名、身份证号）。
    private var known: [String] {
        FieldErrorCue.realNameOrder
    }

    // MARK: - 页面口径

    /// fields 只有本页不认识的名字：要有页内通用错误条（d492f6a 上红：错误条被置空），不标红本页字段。
    func testUnknownOnlyFieldShowsGenericBanner() async throws {
        let (_, page) = try await submit20001(["foo"])
        assertGenericBanner(page, "fields=[foo]")
        assertNoKnownFieldMarked(page, "fields=[foo]")
    }

    /// 服务端组合请求体分支的字段名（D10-2260：body / summary 不是本页字段）：同上，要有通用错误条（d492f6a 上红）。
    func testServerBranchFieldsShowGenericBanner() async throws {
        let (_, page) = try await submit20001(["body", "summary"])
        assertGenericBanner(page, "fields=[body,summary]")
        assertNoKnownFieldMarked(page, "fields=[body,summary]")
    }

    /// fields 为空数组：页内通用错误条、不标红（钉现状）。
    func testEmptyFieldsShowsGenericBanner() async throws {
        let (_, page) = try await submit20001([])
        assertGenericBanner(page, "fields=[]")
        XCTAssertEqual(page.state.fieldErrors, [], "fields=[]：没有字段错误")
    }

    /// fields 全是本页字段：照旧字段标红（首错定位姓名）、不出错误条（钉现状）。
    func testKnownFieldsMarkedWithoutBanner() async throws {
        let (_, page) = try await submit20001(known)
        let tag = "fields=\(known)"
        XCTAssertNil(page.state.error, "\(tag)：字段旁提示承担，不另出错误条")
        assertMarked(page, known, first: known.first, tag)
    }

    /// 混有认识与不认识（D10-3894：有认识的就不出通用错误条）：认识的标红、首错定位落在本页字段上，不出错误条（钉现状）。
    func testMixedFieldsMarkKnownWithoutBanner() async throws {
        let mixed = ["foo", RealNameController.fieldId, "summary"]
        let (_, page) = try await submit20001(mixed)
        let tag = "fields=\(mixed)"
        XCTAssertNil(page.state.error, "\(tag)：有本页字段，不出通用错误条")
        assertMarked(page, [RealNameController.fieldId], first: RealNameController.fieldId, tag)
        XCTAssertFalse(page.state.fieldErrors.contains(RealNameController.fieldName), "\(tag)：没报的姓名不标红")
    }

    // MARK: - 资金事实（各情形各一条，与现状一致）

    func testFundsUnchangedWhenUnknownOnly() async throws {
        try await assertFundsFacts(["foo"])
    }

    func testFundsUnchangedWhenServerBranchFields() async throws {
        try await assertFundsFacts(["body", "summary"])
    }

    func testFundsUnchangedWhenFieldsEmpty() async throws {
        try await assertFundsFacts([])
    }

    func testFundsUnchangedWhenKnownFields() async throws {
        try await assertFundsFacts(known)
    }

    func testFundsUnchangedWhenMixedFields() async throws {
        try await assertFundsFacts(["foo", RealNameController.fieldId])
    }

    // MARK: - 辅助

    /// 20001 + data.fields 的回答。
    private func fieldsReply(_ fields: [String]) throws -> WalletStubProtocol.Reply {
        let encoded = try JSONSerialization.data(withJSONObject: ["fields": fields], options: [.sortedKeys])
        let data = try XCTUnwrap(String(bytes: encoded, encoding: .utf8))
        return .envelope(code: 20001, data: data, headers: [:])
    }

    /// 钱包 → 提现被送进实名页，填写、同意并提交；第 1 次实名提交回 20001 + fields，之后都回成功；等 1 秒观察窗再判。
    private func submit20001(_ fields: [String]) async throws -> (WalletAppFixture, RealNameController) {
        scriptUnverifiedThenVerified()
        let first = try fieldsReply(fields)
        script.on("POST \(Self.path)", first, Self.success)
        let fixture = make()
        let page = try await submitOnce(fixture)
        return (fixture, page)
    }

    /// 页内通用错误条：有、键为通用键、整句有字且不留占位（文案只断言键名与非空）。
    private func assertGenericBanner(_ page: RealNameController, _ tag: String, file: StaticString = #filePath,
                                     line: UInt = #line) {
        let error = page.state.error
        XCTAssertNotNil(error, "\(tag)：要有页内通用错误条（D10-3894）", file: file, line: line)
        XCTAssertEqual(error?.key, Self.genericKey, "\(tag)：通用错误条文案键", file: file, line: line)
        let message = error?.message(WalletDraftTexts()) ?? ""
        XCTAssertFalse(message.isEmpty, "\(tag)：错误条有字", file: file, line: line)
        XCTAssertFalse(message.contains("{") || message.contains("}"), "\(tag)：错误条留了占位", file: file, line: line)
    }

    /// 本页字段一个都不标红（字段旁提示只认 realNameOrder 里的名字）。
    private func assertNoKnownFieldMarked(_ page: RealNameController, _ tag: String, file: StaticString = #filePath,
                                          line: UInt = #line) {
        let marked = page.state.fieldErrors.filter { known.contains($0) }
        XCTAssertEqual(marked, [], "\(tag)：不该标红本页字段", file: file, line: line)
    }

    /// `fields` 都标红、有字段错误事件，按视图同款 `FieldErrorCue`（realNameOrder）首错定位到 `first`。
    private func assertMarked(_ page: RealNameController, _ fields: [String], first: String?, _ tag: String,
                              file: StaticString = #filePath, line: UInt = #line) {
        let state = page.state
        for field in fields {
            XCTAssertTrue(state.fieldErrors.contains(field), "\(tag)：\(field) 要标红", file: file, line: line)
        }
        XCTAssertGreaterThan(state.fieldErrorId, 0, "\(tag)：字段错误事件（首错定位）", file: file, line: line)
        var cue = FieldErrorCue()
        cue.arm(event: "F\(state.fieldErrorId)", errors: state.fieldErrors, order: known)
        XCTAssertEqual(cue.target, first, "\(tag)：首错定位到本页字段", file: file, line: line)
    }

    /// 资金事实（与 e20001_* 向量及 RealnameFundsKeyTests 同口径，不放宽）：观察窗内只 1 次实名提交、1 次同意记录；不按已实名、不显示
    /// 完成、停在实名页；不锁当日、不进禁用期；不发提现。之后表单不变再提交：20001 结束本次键 → 新键，请求体一致，仍不发提现。
    private func assertFundsFacts(_ fields: [String], file: StaticString = #filePath, line: UInt = #line) async throws {
        let tag = "fields=\(fields)"
        let (fixture, page) = try await submit20001(fields)
        XCTAssertEqual(realnamePosts.count, 1, "\(tag)：不自动重发", file: file, line: line)
        XCTAssertEqual(consentPosts.count, 1, "\(tag)：同意只记 1 次", file: file, line: line)
        XCTAssertFalse(fixture.wallet.realnameVerified(), "\(tag)：不按已实名", file: file, line: line)
        XCTAssertNil(page.state.done, "\(tag)：不显示完成", file: file, line: line)
        XCTAssertEqual(fixture.router.path.last?.route, WalletRoutes.realName, "\(tag)：停在实名页", file: file, line: line)
        XCTAssertFalse(page.state.lockedToday, "\(tag)：不锁当日", file: file, line: line)
        XCTAssertFalse(page.gate.active, "\(tag)：不进禁用期", file: file, line: line)
        XCTAssertFalse(page.state.submitting, "\(tag)：提交已结束", file: file, line: line)
        XCTAssertTrue(posts.isEmpty, "\(tag)：不发提现", file: file, line: line)
        await waitUntil("\(tag)：没有恢复可提交", file: file, line: line) { page.submitEnabled }
        submitWithConsent(page)
        await awaitPosts(2, file: file, line: line)
        let sent = realnamePosts
        XCTAssertEqual(sent.count, 2, "\(tag)：再提交恰好 1 次", file: file, line: line)
        guard sent.count >= 2 else { return }
        XCTAssertTrue(sent[0].body == sent[1].body, "\(tag)：表单未改，请求体一致（不打印）", file: file, line: line)
        XCTAssertNotNil(key(sent[0]), "\(tag)：首次提交带幂等键", file: file, line: line)
        XCTAssertNotEqual(key(sent[0]), key(sent[1]), "\(tag)：20001 结束本次键，再提交用新键", file: file, line: line)
        await waitUntil("\(tag)：再提交成功后没有按已实名", file: file, line: line) { fixture.wallet.realnameVerified() }
        XCTAssertEqual(realnamePosts.count, 2, "\(tag)：成功后不重放", file: file, line: line)
        XCTAssertTrue(posts.isEmpty, "\(tag)：实名成功不重放提现", file: file, line: line)
    }
}
