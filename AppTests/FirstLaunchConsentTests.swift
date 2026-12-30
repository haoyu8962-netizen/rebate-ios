import Config
@testable import Couli
import Foundation
import Privacy
import XCTest

final class FirstLaunchConsentTests: MeTestCase {
    private let originalTap: Int64 = 1_735_689_600_123

    func testRegistrationUsesOriginalTapAndSendsOnce() async throws {
        let fixture = make(account: nil)
        fixture.privacyStore.commitConsent(version: "1", atMillis: originalTap)
        let privacy = fixture.routing.privacy
        let report = try XCTUnwrap(privacy.pendingFirstConsent)
        let network = fixture.network
        async let first: Void = network.reportFirstConsent(report)
        async let other: Void = network.reportFirstConsent(report)
        _ = await (first, other)
        XCTAssertNil(privacy.pendingFirstConsent)
        let calls = requests("POST", "/v1/consents")
        XCTAssertEqual(calls.count, 1)
        let sent = try XCTUnwrap(calls.first)
        XCTAssertEqual(Set(sent.json.keys), ["type", "accepted", "channel", "version", "client_at"])
        XCTAssertEqual(sent.json["type"] as? String, "privacy")
        XCTAssertEqual(sent.json["accepted"] as? Bool, true)
        XCTAssertEqual(sent.json["version"] as? Int, 1)
        XCTAssertEqual(sent.json["channel"] as? String, "first_launch")
        XCTAssertEqual(sent.json["client_at"] as? String, "2025-01-01T08:00:00.123+08:00")
        XCTAssertNotNil(sent.header("X-Device-Id"))
        XCTAssertNil(sent.header("Authorization"))
    }

    func testOldConsentAndCancelledConsentNeverStart() async throws {
        let fixture = make(account: nil)
        let privacy = fixture.routing.privacy
        fixture.privacyStore.commitConsent(version: "1", atMillis: originalTap)
        let old = try XCTUnwrap(privacy.pendingFirstConsent)
        fixture.privacyStore.commitConsent(version: "1", atMillis: originalTap + 1)
        await fixture.network.reportFirstConsent(old)
        let latest = try XCTUnwrap(privacy.pendingFirstConsent)
        let permit = privacy.firstLaunchPermit
        privacy.cancelFirstConsent()
        XCTAssertFalse(permit.check())
        await fixture.network.reportFirstConsent(latest)
        XCTAssertNil(privacy.pendingFirstConsent)
        XCTAssertTrue(requests("POST", "/v1/consents").isEmpty)
    }

    func testRestartsOnlyResumePendingAndWithdrawalClearsPersistedReceipt() {
        let first = UserDefaultsPrivacyStore(defaults: defaults)
        first.decisionRaw = PrivacyDecision.consented.rawValue
        first.consentedAtMillis = originalTap
        first.consentedVersion = "1"
        XCTAssertFalse(first.firstLaunchPending, "历史版本的决定不补造记录")
        first.commitConsent(version: "2", atMillis: originalTap)
        let restarted = UserDefaultsPrivacyStore(defaults: defaults)
        XCTAssertTrue(restarted.firstLaunchPending)
        XCTAssertEqual(restarted.consentedAtMillis, originalTap)
        restarted.firstLaunchPending = false
        XCTAssertFalse(first.firstLaunchPending)
        restarted.commitConsent(version: "3", atMillis: originalTap + 1)
        XCTAssertTrue(first.firstLaunchPending)
        XCTAssertTrue(restarted.commitWithdrawalVerified())
        XCTAssertFalse(first.firstLaunchPending)
        XCTAssertNil(first.consentedAtMillis)
        XCTAssertNil(first.consentedVersion)
    }

    func testUndecidedAndBasicModeDoNotSend() async {
        for decision in ["basic_mode", "undecided"] {
            let fixture = make(account: nil, decision: decision)
            fixture.privacyStore.firstLaunchPending = true
            fixture.privacyStore.consentedVersion = "1"
            fixture.privacyStore.consentedAtMillis = originalTap
            XCTAssertNil(fixture.routing.privacy.pendingFirstConsent)
            await fixture.network.reportFirstConsent(FirstLaunchConsent(version: 1, at: originalTap))
        }
        XCTAssertTrue(requests("POST", "/v1/consents").isEmpty)
    }

    func testFailedResponseDoesNotAutomaticallyReplayNonIdempotentInsert() async throws {
        let fixture = make(account: nil)
        fixture.privacyStore.commitConsent(version: "1", atMillis: originalTap)
        script.fail("POST /v1/consents", 50001)
        let report = try XCTUnwrap(fixture.routing.privacy.pendingFirstConsent)
        await fixture.network.reportFirstConsent(report)
        await fixture.network.reportFirstConsent(report)
        XCTAssertNil(fixture.routing.privacy.pendingFirstConsent)
        XCTAssertEqual(requests("POST", "/v1/consents").count, 1)
    }
}
