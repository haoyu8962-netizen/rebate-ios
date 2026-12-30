import Foundation
import XCTest
@testable import Privacy

final class PrivacyRenewalTests: XCTestCase {
    private func make(_ store: any PrivacyStore, _ privacy: Int = 2, _ terms: Int = 3) -> PrivacyGate {
        PrivacyGate(
            store: store, clock: { 99 }, bundledPolicyVersion: String(privacy), bundledAgreementVersion: String(terms)
        )
    }

    func testEitherEditionCanRequireANewColdStartPrompt() {
        let store = MemoryPrivacyStore()
        let first = make(store)
        first.agree(now: 100)
        XCTAssertEqual(store.consentedVersion, "2")
        XCTAssertEqual(store.consentedAgreementVersion, "3")
        XCTAssertTrue(store.firstLaunchPending)
        XCTAssertEqual(make(store).state(now: 101).decision, .consented)
        for (policy, terms) in [(3, 3), (2, 4), (3, 4)] {
            XCTAssertEqual(make(store, policy, terms).state(now: 102).promptStage, .first)
        }
        XCTAssertFalse(first.state(now: 103).mustPrompt)
    }

    func testAcceptOnlyVersionsActuallyPresentedAndNeverRegress() {
        let store = MemoryPrivacyStore()
        let first = make(store)
        first.agree(now: 100, displayed: ConsentVersions(privacy: 2, agreement: 1))
        XCTAssertTrue(first.state(now: 101).mustPrompt)
        XCTAssertNil(store.consentedVersion)
        first.agree(now: 102, displayed: ConsentVersions(privacy: 4, agreement: 5))
        XCTAssertEqual(store.consentedVersion, "4")
        XCTAssertEqual(store.consentedAgreementVersion, "5")
        XCTAssertEqual(store.consentedAtMillis, 102)
        XCTAssertFalse(first.acceptedRenewal(now: 103, displayed: ConsentVersions(privacy: 3, agreement: 6)))
        XCTAssertFalse(first.acceptedRenewal(now: 104, displayed: ConsentVersions(privacy: 5, agreement: 4)))
        XCTAssertEqual(store.consentedAtMillis, 102)
        XCTAssertTrue(first.acceptedRenewal(now: 105, displayed: ConsentVersions(privacy: 5, agreement: 5)))
        XCTAssertFalse(store.firstLaunchPending)
        XCTAssertEqual(store.consentedAtMillis, 105)
        XCTAssertEqual(store.consentedVersion, "5")
        XCTAssertEqual(store.consentedAgreementVersion, "5")
    }

    func testDecliningIsNotWithdrawalAndReagreementRegistersAgain() {
        let store = MemoryPrivacyStore()
        let gate = make(store)
        var cleanups = 0
        var starts = 0
        gate.withdrawalCleanup = { cleanups += 1 }
        gate.registerDeviceRegistration { done in starts += 1; done(true) }
        gate.agree(now: 100)
        gate.onConsented(now: 100)
        XCTAssertEqual(starts, 1)
        gate.declinedRenewal()
        XCTAssertFalse(store.firstLaunchPending)
        XCTAssertTrue(store.basicMode)
        XCTAssertEqual(store.consentedVersion, "2")
        XCTAssertEqual(store.consentedAgreementVersion, "3")
        XCTAssertEqual(store.consentedAtMillis, 100)
        XCTAssertFalse(make(store, 4, 4).state(now: 103).mustPrompt)
        XCTAssertFalse(gate.acceptedRenewal(now: 104, displayed: ConsentVersions(privacy: 4, agreement: 4)))
        gate.requestFullFunction(now: 105)
        gate.agree(now: 106, displayed: ConsentVersions(privacy: 4, agreement: 4))
        gate.onConsented(now: 106)
        XCTAssertEqual(gate.state(now: 107).decision, .consented)
        XCTAssertEqual(starts, 2)
        XCTAssertEqual(cleanups, 0)
        XCTAssertTrue(store.firstLaunchPending)
        gate.withdraw(now: 108)
        XCTAssertNil(store.consentedVersion)
        XCTAssertNil(store.consentedAgreementVersion)
        XCTAssertEqual(cleanups, 1)
    }

    func testAtomicPublishedConsentIsSeparateFromDraftAndClearedOnWithdrawal() throws {
        let key = "couli.agreements.test." + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: key))
        defer { defaults.removePersistentDomain(forName: key) }
        let first = UserDefaultsPrivacyStore(defaults: defaults, context: .published)
        let gate = make(first)
        gate.agree(now: 100)
        XCTAssertTrue(gate.acceptedRenewal(now: 103, displayed: ConsentVersions(privacy: 4, agreement: 5)))
        let resumed = UserDefaultsPrivacyStore(defaults: defaults, context: .published)
        XCTAssertEqual(resumed.consentedAgreementVersion, "5")
        XCTAssertEqual(resumed.consentedVersion, "4")
        XCTAssertEqual(resumed.consentedAtMillis, 103)
        XCTAssertFalse(resumed.firstLaunchPending)
        XCTAssertNil(UserDefaultsPrivacyStore(defaults: defaults, context: .review(2)).consentedAgreementVersion)
        gate.declinedRenewal()
        XCTAssertTrue(resumed.basicMode)
        XCTAssertEqual(resumed.consentedAgreementVersion, "5")
        first.commitWithdrawal()
        XCTAssertNil(resumed.consentedAgreementVersion)
        XCTAssertNil(resumed.consentedVersion)
    }
}
