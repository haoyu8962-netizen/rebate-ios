@testable import Couli
import CouliNetwork
import Foundation
import Privacy
import Session
import XCTest

final class PrivacyRenewalIntegrationTests: MeTestCase {
    private let protected = "GET /v1/me"
    private let consent = "POST /v1/consents"
    private let data = #"{"consent_type":"privacy"}"#

    private func fixture(online: Bool = true) throws -> MeAppFixture {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(suiteName)
        addTeardownBlock { try? FileManager.default.removeItem(at: directory) }
        let book = try PublishedFixture.library(in: directory, fetch: {
            online ? try? PublishedFixture.publication($0, version: 2) : nil
        })
        return MeAppFixture.make(suiteName: suiteName, defaults: defaults, agreements: book)
    }

    private func challenge(_ fixture: MeAppFixture) -> Task<ApiResult, Never> {
        Task { await fixture.client.send(ApiCall(operationId: "getMe")) }
    }

    private func failure(_ task: Task<ApiResult, Never>) async {
        let result = await task.value
        guard case .failure(10004, _, _, _, _, _) = result else { return XCTFail("unexpected \(result)") }
    }

    func testTwoProtectedCallsShareOneReportAndReplayOnlyAfterAcknowledgement() async throws {
        let fixture = try fixture()
        let owner = fixture.network.ownershipNow()
        let renewal = fixture.routing.privacy.renewal
        defer { renewal.invalidate() }
        let blocked = WalletStubProtocol.Reply.envelope(code: 10004, data: data, headers: [:])
        script.on(protected, blocked, blocked, .envelope(code: 0, data: MeSamples.me(), headers: [:]))
        let first = challenge(fixture)
        let second = challenge(fixture)
        defer { first.cancel(); second.cancel() }
        await waitUntil { renewal.waiting == 2 && renewal.phase == .reading("privacy") }
        guard renewal.waiting == 2 else { return }
        XCTAssertEqual(renewal.article?.version, 2)
        XCTAssertEqual(requests("GET", "/v1/me").count, 2)
        renewal.agree()
        XCTAssertTrue(requests("POST", "/v1/consents").isEmpty)
        renewal.finishedReading()
        renewal.open(.userAgreement)
        XCTAssertEqual(renewal.article?.type, "agreement")
        renewal.finishedReading()
        renewal.disagree()
        renewal.open(.privacyPolicy)
        renewal.finishedReading()
        XCTAssertEqual(renewal.phase, .second)
        renewal.agree()
        renewal.agree()
        await waitUntil { !renewal.active }
        guard !renewal.active else { return }
        for result in await [first.value, second.value] {
            guard case .success = result else { return XCTFail("unexpected \(result)") }
        }
        let writes = requests("POST", "/v1/consents")
        XCTAssertEqual(writes.count, 1)
        let sent = try XCTUnwrap(writes.first)
        XCTAssertEqual(sent.header("Authorization"), "Bearer at-user-a")
        XCTAssertNotNil(sent.header("X-Device-Id"))
        XCTAssertEqual(sent.json["type"] as? String, "privacy")
        XCTAssertEqual(sent.json["version"] as? Int, 2)
        XCTAssertEqual(sent.json["accepted"] as? Bool, true)
        XCTAssertEqual(fixture.privacyStore.consentedVersion, "2")
        XCTAssertEqual(fixture.privacyStore.consentedAtMillis, 1)
        XCTAssertNil(fixture.routing.privacy.pendingFirstConsent)
        XCTAssertEqual(fixture.network.ownershipNow(), owner)
        XCTAssertEqual(requests("GET", "/v1/me").count, 4)
    }

    func testTwoRefusalsPreserveConsentAndTokensAndStopBothRequestsUntilReagreement() async throws {
        let fixture = try fixture()
        let owner = fixture.network.ownershipNow()
        let privacy = fixture.routing.privacy
        let renewal = privacy.renewal
        defer { renewal.invalidate() }
        fixture.privacyStore.consentedAtMillis = 99
        script.fail(protected, 10004, data: data)
        let first = challenge(fixture)
        let second = challenge(fixture)
        defer { first.cancel(); second.cancel() }
        await waitUntil { renewal.waiting == 2 && renewal.phase == .reading("privacy") }
        guard renewal.waiting == 2 else { return }
        renewal.finishedReading()
        renewal.stillDisagree()
        XCTAssertEqual(renewal.phase, .first)
        renewal.disagree()
        XCTAssertEqual(renewal.phase, .second)
        XCTAssertEqual(privacy.state.decision, .consented)
        renewal.stillDisagree()
        XCTAssertEqual(privacy.state.decision, .basicMode)
        XCTAssertFalse(renewal.active)
        guard !renewal.active else { return }
        await failure(first)
        await failure(second)
        XCTAssertTrue(requests("POST", "/v1/consents").isEmpty)
        XCTAssertEqual(fixture.privacyStore.consentedAtMillis, 99)
        XCTAssertEqual(fixture.privacyStore.consentedVersion, "1")
        XCTAssertFalse(fixture.privacyStore.withdrawalCleanupPending)
        let baseline = fixture.store.reads
        XCTAssertNil(fixture.network.ownershipNow().account)
        XCTAssertNil(fixture.client.isolatedAccount)
        XCTAssertNil(fixture.client.isolatedSessionScope)
        XCTAssertFalse(fixture.client.currentIdentity(credentialsReadable: true).member)
        _ = await fixture.client.send(ApiCall(operationId: "getMe"))
        XCTAssertEqual(requests("GET", "/v1/me").count, 2)
        _ = await fixture.client.send(ApiCall(operationId: "getConfig"))
        let anonymous = try XCTUnwrap(requests("GET", "/v1/config").last)
        XCTAssertNil(anonymous.header("Authorization"))
        XCTAssertNil(anonymous.header("X-Device-Id"))
        XCTAssertNil(anonymous.header("X-Sign"))
        XCTAssertEqual(fixture.store.reads, baseline)
        privacy.requestFullFunction()
        privacy.agree()
        let resumed = fixture.network.ownershipNow()
        XCTAssertEqual(resumed.account, owner.account)
        XCTAssertEqual(resumed.generation, owner.generation)
        XCTAssertNotEqual(resumed.epoch, owner.epoch)
        XCTAssertEqual(fixture.privacyStore.consentedVersion, "2")
        XCTAssertEqual(privacy.state.decision, .consented)
    }

    func testUnverifiedOnlinePolicyCannotBeAccepted() async throws {
        let fixture = try fixture(online: false)
        let renewal = fixture.routing.privacy.renewal
        defer { renewal.invalidate() }
        script.fail(protected, 10004, data: data)
        let call = challenge(fixture)
        defer { call.cancel() }
        await waitUntil { renewal.phase == .unavailable }
        renewal.disagree()
        renewal.agree()
        await waitUntil { renewal.phase == .unavailable }
        XCTAssertTrue(requests("POST", "/v1/consents").isEmpty)
        XCTAssertEqual(requests("GET", "/v1/me").count, 1)
        XCTAssertEqual(fixture.privacyStore.consentedVersion, "1")
    }

    func testFailedReportIsNotRetriedWithoutUserAndDoesNotReplay() async throws {
        let fixture = try fixture()
        let renewal = fixture.routing.privacy.renewal
        defer { renewal.invalidate() }
        script.fail(protected, 10004, data: data)
        script.fail(consent, 50001)
        let call = challenge(fixture)
        defer { call.cancel() }
        await waitUntil { renewal.phase == .reading("privacy") }
        renewal.finishedReading()
        renewal.agree()
        await waitUntil { renewal.phase == .unconfirmed }
        renewal.agree()
        XCTAssertEqual(requests("POST", "/v1/consents").count, 1)
        XCTAssertEqual(requests("GET", "/v1/me").count, 1)
        XCTAssertEqual(fixture.privacyStore.consentedVersion, "1")
        XCTAssertEqual(fixture.routing.privacy.state.decision, .consented)
    }

    func testCancellationAndLogoutCannotAuthorizeOldRequest() async throws {
        let fixture = try fixture()
        let renewal = fixture.routing.privacy.renewal
        defer { renewal.invalidate() }
        script.fail(protected, 10004, data: data)
        let call = challenge(fixture)
        defer { call.cancel() }
        await waitUntil { renewal.phase == .reading("privacy") }
        call.cancel()
        await waitUntil { !renewal.active }
        let next = challenge(fixture)
        defer { next.cancel() }
        await waitUntil { renewal.phase == .reading("privacy") }
        renewal.finishedReading()
        fixture.client.invalidateSessions()
        renewal.agree()
        XCTAssertFalse(renewal.active)
        XCTAssertTrue(requests("POST", "/v1/consents").isEmpty)
        XCTAssertEqual(requests("GET", "/v1/me").count, 2)
    }
}
