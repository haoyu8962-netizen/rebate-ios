import Foundation
import Privacy
import XCTest

final class PrivacyDocumentContextTests: XCTestCase {
    func testReviewNeverBecomesPublishedConsentEvenWhenVersionsMatch() throws {
        let name = "test.consent." + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        let draft = UserDefaultsPrivacyStore(defaults: defaults, context: .review(2))
        let later = UserDefaultsPrivacyStore(defaults: defaults, context: .review(3))
        let release = UserDefaultsPrivacyStore(defaults: defaults, context: .published)
        draft.commitConsent(version: "2", atMillis: 100)
        XCTAssertEqual(draft.decisionRaw, PrivacyDecision.consented.rawValue)
        XCTAssertEqual(draft.consentedAtMillis, 100)
        XCTAssertFalse(draft.firstLaunchPending)
        XCTAssertEqual(later.decisionRaw, PrivacyDecision.notDecided.rawValue)
        XCTAssertEqual(release.decisionRaw, PrivacyDecision.notDecided.rawValue)
        XCTAssertNil(release.consentedVersion)
        XCTAssertNil(release.consentedAtMillis)
        XCTAssertFalse(release.firstLaunchPending)
        release.commitConsent(version: "2", atMillis: 200)
        let relaunched = UserDefaultsPrivacyStore(defaults: defaults, context: .published)
        XCTAssertEqual(relaunched.consentedAtMillis, 200)
        XCTAssertTrue(relaunched.firstLaunchPending)
        XCTAssertEqual(draft.decisionRaw, PrivacyDecision.notDecided.rawValue)
        XCTAssertFalse(draft.firstLaunchPending)
    }

    func testLegacyInternalBuildBasicModeAndWithdrawalCannotGrantProductionConsent() throws {
        let name = "test.consent." + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        let original = UserDefaultsPrivacyStore(defaults: defaults)
        let draft = UserDefaultsPrivacyStore(defaults: defaults, context: .review(2))
        let released = UserDefaultsPrivacyStore(defaults: defaults, context: .published)
        original.commitConsent(version: "5", atMillis: 100)
        XCTAssertEqual(released.decisionRaw, PrivacyDecision.notDecided.rawValue)
        XCTAssertFalse(released.firstLaunchPending)
        XCTAssertNil(released.consentedVersion)
        draft.commitBasicMode()
        XCTAssertEqual(released.decisionRaw, PrivacyDecision.basicMode.rawValue)
        draft.commitConsent(version: "2", atMillis: 200)
        draft.commitWithdrawal()
        XCTAssertEqual(released.decisionRaw, PrivacyDecision.basicMode.rawValue)
        XCTAssertTrue(released.withdrawalCleanupPending)
        XCTAssertNil(released.consentedVersion)
        XCTAssertNil(released.consentedAtMillis)
    }
}
