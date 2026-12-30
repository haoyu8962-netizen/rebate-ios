import CouliNetwork
import Foundation
@testable import Login
import Session
import XCTest

/// BR-ID-06 并号集成。使用真实管线和会话存储的内存实现，所有请求都由 URLProtocol 截获。
@MainActor
final class BindPhoneMergeTests: XCTestCase {
    private static let path = "/v1/auth/merge"
    private static let ticket = "opaque/票据+1"

    private func offer(_ response: LoginStubProtocol.Reply) async throws -> BindFixture {
        let path = Self.path
        let ticket = Self.ticket
        LoginStubProtocol.install { request in
            switch request.path {
            case Paths.bindPhone:
                failReply(30411, data: #"{"reason":"mergeable","merge_ticket":"\#(ticket)"}"#)
            case path:
                response
            default:
                okReply()
            }
        }
        let harness = OAuthHarness()
        try harness.seedSession(account: "source")
        harness.phone.record(false, generation: harness.client.sessionGeneration)
        let log = BindHooksLog()
        let controller = harness.bindController(log)
        controller.appeared()
        controller.setPhone("13800001234")
        controller.setCode("123456")
        controller.submit()
        await waitUntil { controller.dialog != nil }
        let id = try XCTUnwrap(controller.dialog?.id)
        XCTAssertEqual(controller.dialog, .merge(ticket: ticket, phone: "138****1234", id: id))
        XCTAssertTrue(LoginStubProtocol.requests(path: path).isEmpty)
        return BindFixture(harness: harness, log: log, controller: controller)
    }

    private func confirm(_ fixture: BindFixture) throws {
        let id = try XCTUnwrap(fixture.controller.dialog?.id)
        fixture.controller.confirmMerge(dialogId: id)
        fixture.controller.confirmMerge(dialogId: id)
    }

    func testVerifiedMergeChangesOwnerOnlyOnce() async throws {
        let fixture = try await offer(okReply(loginData(scope: "full")))
        let harness = fixture.harness
        let source = fixture.controller.owner
        var changes = [BindMergeChange]()
        harness.bind.onMergeChange = { changes.append($0) }
        try confirm(fixture)
        await waitUntil { !fixture.controller.submitting }
        let sent = LoginStubProtocol.requests(path: Self.path)
        XCTAssertEqual(sent.count, 1)
        let request = try XCTUnwrap(sent.first)
        XCTAssertEqual(bodyObject(request.body) as? [String: String], ["merge_ticket": Self.ticket])
        XCTAssertEqual(request.headers[HeaderNames.authorization], "Bearer at-0")
        XCTAssertNotNil(request.headers[HeaderNames.sign])
        let key = try XCTUnwrap(request.headers[HeaderNames.idempotencyKey])
        XCTAssertNotEqual(
            key,
            LoginStubProtocol.requests(path: Paths.bindPhone).first?.headers[HeaderNames.idempotencyKey]
        )
        XCTAssertEqual(
            changes,
            [BindMergeChange(source: source, generation: source.request.generation + 1, saved: true)]
        )
        XCTAssertEqual(harness.client.isolatedAccount, "u1")
        XCTAssertEqual(harness.client.isolatedSessionScope, "full")
        XCTAssertEqual(harness.phone.bound(generation: harness.client.sessionGeneration), true)
        XCTAssertTrue(harness.bound.isEmpty)
        XCTAssertTrue(fixture.log.completed.isEmpty)
        XCTAssertEqual(fixture.controller.code, "")
        XCTAssertFalse(harness.bind.writing(source))
    }

    func testGenericCallCannotCauseMerge() async throws {
        let fixture = try await offer(okReply(loginData(scope: "full")))
        let call = ApiCall(operationId: "mergeAccount", body: #"{"merge_ticket":"other"}"#)
        let result = await fixture.harness.client.send(call)
        XCTAssertEqual(result, .localReject(reason: LocalRejectReason.invalidCall))
        XCTAssertTrue(LoginStubProtocol.requests(path: Self.path).isEmpty)
        XCTAssertEqual(fixture.harness.client.isolatedAccount, "source")
    }

    func testExpiredOrHiddenOfferIsCleared() async throws {
        for hidden in [false, true] {
            let fixture = try await offer(okReply(loginData(scope: "full")))
            let id = try XCTUnwrap(fixture.controller.dialog?.id)
            if hidden {
                fixture.controller.disappeared()
                fixture.controller.appeared()
            } else {
                fixture.harness.advance(seconds: 300)
            }
            fixture.controller.confirmMerge(dialogId: id)
            XCTAssertNil(fixture.controller.dialog)
            XCTAssertFalse(fixture.controller.submitting)
            XCTAssertTrue(LoginStubProtocol.requests(path: Self.path).isEmpty)
            XCTAssertEqual(fixture.harness.client.isolatedAccount, "source")
        }
    }

    func testLateMergeCannotOverwriteAnotherLogin() async throws {
        let fixture = try await offer(.hold("merge"))
        var changes = [BindMergeChange]()
        fixture.harness.bind.onMergeChange = { changes.append($0) }
        try confirm(fixture)
        await waitUntil { LoginStubProtocol.isHeld("merge") }
        try fixture.harness.seedSession(account: "other")
        LoginStubProtocol.release("merge", with: okReply(loginData(scope: "full")))
        await waitUntil { !fixture.controller.submitting }
        XCTAssertEqual(fixture.harness.client.isolatedAccount, "other")
        XCTAssertTrue(changes.isEmpty)
        XCTAssertNil(fixture.controller.notice)
    }

    func testConfirmedMergeSettlesAfterPagePops() async throws {
        let fixture = try await offer(.hold("merge"))
        var changes = [BindMergeChange]()
        fixture.harness.bind.onMergeChange = { changes.append($0) }
        try confirm(fixture)
        await waitUntil { LoginStubProtocol.isHeld("merge") }
        fixture.controller.invalidate()
        LoginStubProtocol.release("merge", with: okReply(loginData(scope: "full")))
        await waitUntil { !changes.isEmpty }
        XCTAssertEqual(changes.first?.saved, true)
        XCTAssertEqual(fixture.harness.client.isolatedAccount, "u1")
        XCTAssertTrue(fixture.log.completed.isEmpty)
    }

    func testDeletionOnlyIsNeverPromotedToFull() async throws {
        let fixture = try await offer(okReply(loginData(scope: "deletion_only")))
        try confirm(fixture)
        await waitUntil { !fixture.controller.submitting }
        XCTAssertEqual(fixture.harness.client.isolatedSessionScope, "deletion_only")
        XCTAssertNil(fixture.harness.phone.bound(generation: fixture.harness.client.sessionGeneration))
    }

    func testIdentityOrStorageFailureNeverUsesRevokedSource() async throws {
        let valid = loginData(scope: "full")
        for data in [
            valid.replacingOccurrences(of: "false", with: "0"), loginData(scope: "full", isNew: true),
            valid.replacingOccurrences(of: "u1", with: "source"), valid.replacingOccurrences(of: "u1", with: ""),
            loginData(scope: "invalid"), "{}", valid,
        ] {
            let fixture = try await offer(okReply(data))
            fixture.harness.tokens.failSaves = data == valid
            var changes = [BindMergeChange]()
            fixture.harness.bind.onMergeChange = { changes.append($0) }
            try confirm(fixture)
            await waitUntil { !fixture.controller.submitting }
            XCTAssertNil(fixture.harness.client.isolatedAccount)
            XCTAssertEqual(changes.count, 1)
            XCTAssertEqual(changes.first?.saved, false)
            XCTAssertEqual(changes.first?.generation, fixture.harness.client.sessionGeneration)
        }
    }

    func testBusinessErrorsDoNotTriggerAnotherMergeOrLoseSession() async throws {
        for code in [30411, 10010, 50001, 42901] {
            let fixture = try await offer(failReply(code, data: #"{"reason":"mergeable","merge_ticket":"other"}"#))
            try confirm(fixture)
            await waitUntil { !fixture.controller.submitting }
            XCTAssertEqual(LoginStubProtocol.requests(path: Self.path).count, 1)
            XCTAssertNil(fixture.controller.dialog)
            XCTAssertNotNil(fixture.controller.notice)
            XCTAssertEqual(fixture.harness.bind.writeGated(fixture.controller.owner), code == 42901)
            XCTAssertEqual(fixture.harness.client.isolatedAccount, "source")
        }
    }

    func testLostReplyDoesNotRetryOrLeavePersistentTicket() async throws {
        let fixture = try await offer(.disconnect)
        try confirm(fixture)
        await waitUntil { !fixture.controller.submitting }
        XCTAssertEqual(LoginStubProtocol.requests(path: Self.path).count, 1)
        XCTAssertEqual(fixture.controller.notice?.text, BindPhoneKeys.mergeUnavailable)
        XCTAssertNil(fixture.controller.dialog)
        XCTAssertNil(fixture.controller.pending)
        XCTAssertEqual(fixture.harness.client.isolatedAccount, "source")
    }
}

/// 一个绑手机页执行器的测试组合。
@MainActor
struct BindFixture {
    let harness: OAuthHarness
    let log: BindHooksLog
    let controller: BindPhoneController
}
