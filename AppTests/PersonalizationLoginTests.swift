@testable import Couli
import Foundation
import Login
import MeCore
import XCTest

/// BR-ID-13：走 AppLogin 与 AppMe 的真实接线，只有 HTTP 传输使用测试替身。
@MainActor
final class PersonalizationLoginTests: MeTestCase {
    private let timestamp: Int64 = 1_700_000_000_123
    private let path = "/v1/auth/login/sms"

    private func logIn(_ fixture: MeAppFixture, off: Any?, restricted: Bool = false) async throws -> [String: Any] {
        var data: [String: Any] = [
            "user_id": "account", "is_new_user": false,
            "tokens": ["access_token": "a", "refresh_token": "b", "session_scope": "full"],
        ]
        if let off {
            data["personalization_off"] = off
        }
        let json = try JSONSerialization.data(withJSONObject: data)
        script.ok("POST " + path, try XCTUnwrap(String(data: json, encoding: .utf8)))
        _ = await fixture.login.service.login(
            phone: "13800138000", code: "123456", consentAtMillis: 1, invite: "", restricted: restricted
        )
        let request = try XCTUnwrap(requests("POST", path).first)
        XCTAssertTrue(fixture.login.loggedIn)
        return try XCTUnwrap(JSONSerialization.jsonObject(with: Data(request.body.utf8)) as? [String: Any])
    }

    func testLoginReportsOfferedDocumentsEvenIfTheConfigExampleIsDifferent() async throws {
        let fixture = make(account: nil)
        let bundle = try XCTUnwrap(BundledAgreements.current)
        let privacy = try XCTUnwrap(bundle.document(type: "privacy"))
        let agreement = try XCTUnwrap(bundle.document(type: "agreement"))
        let body = try await logIn(fixture, off: nil)
        let versions = try XCTUnwrap(body["legal_versions"] as? [String: Int])
        XCTAssertEqual(versions, ["privacy": Int(privacy.version), "agreement": Int(agreement.version)])
        XCTAssertEqual(String(privacy.version), BundledLegal.privacyPolicyVersion)
    }

    func testLocalOptOutSentAndRetainedWithOlderServer() async throws {
        let fixture = make(account: nil)
        XCTAssertTrue(fixture.local.setPersonalization(false, now: timestamp))
        let body = try await logIn(fixture, off: nil)
        let preference = try XCTUnwrap(body["personalization"] as? [String: Any])
        XCTAssertEqual(Set(preference.keys), ["off", "switched_at"])
        XCTAssertEqual(preference["off"] as? Bool, true)
        XCTAssertEqual(preference["switched_at"] as? String, "2023-11-14T22:13:20.123Z")
        XCTAssertTrue(fixture.local.personalizationOffNow)
        XCTAssertEqual(fixture.local.personalizationChangedAt, timestamp)
    }

    func testNoLocalChangeOmitsFieldAndHonorsTheAccountChoice() async throws {
        let fixture = make(account: nil)
        let body = try await logIn(fixture, off: true)
        XCTAssertNil(body["personalization"])
        XCTAssertTrue(fixture.local.personalizationOffNow)
        XCTAssertFalse(fixture.local.personalizationOn)
        XCTAssertNil(fixture.local.personalizationChangedAt, "不杜撰用户切换时间")
    }

    func testServerOverrideDoesNotReusePreviousSwitchTime() async throws {
        let fixture = make(account: nil)
        XCTAssertTrue(fixture.local.setPersonalization(false, now: timestamp))
        XCTAssertTrue(fixture.local.markGuideClosed(9))
        _ = try await logIn(fixture, off: false)
        XCTAssertTrue(fixture.local.personalizationOn)
        XCTAssertFalse(fixture.local.personalizationOffNow)
        XCTAssertNil(fixture.local.personalizationChangedAt)
        XCTAssertEqual(fixture.local.guideClosedAt, 9)
    }

    func testUnsavedSwitchAndLoginHeaderUseSameChoiceAndTime() async throws {
        let fixture = make(account: nil)
        let local = fixture.local
        XCTAssertTrue(local.setPersonalization(true, now: 1))
        fixture.localFile.failWrite = true
        defer { fixture.localFile.failWrite = false }
        XCTAssertFalse(local.setPersonalization(false, now: timestamp))
        XCTAssertTrue(local.personalizationOn)
        XCTAssertEqual(local.personalizationChangedAt, 1)
        XCTAssertTrue(local.personalizationOffNow)
        XCTAssertEqual(local.activePersonalizationChangedAt, timestamp)
        let body = try await logIn(fixture, off: nil)
        let preference = try XCTUnwrap(body["personalization"] as? [String: Any])
        XCTAssertEqual(preference["off"] as? Bool, true)
        XCTAssertEqual(preference["switched_at"] as? String, "2023-11-14T22:13:20.123Z")
    }

    func testRestrictedLoginNeverSendsOrAppliesPreferences() async throws {
        let fixture = make(account: nil)
        XCTAssertTrue(fixture.local.setPersonalization(false, now: timestamp))
        let body = try await logIn(fixture, off: false, restricted: true)
        XCTAssertNil(body["personalization"])
        XCTAssertTrue(fixture.local.personalizationOffNow)
        XCTAssertEqual(fixture.local.personalizationChangedAt, timestamp)
    }

    func testNumericValueCannotMasqueradeAsConsent() async throws {
        let fixture = make(account: nil)
        XCTAssertTrue(fixture.local.setPersonalization(false, now: timestamp))
        _ = try await logIn(fixture, off: 0)
        XCTAssertTrue(fixture.local.personalizationOffNow)
        XCTAssertEqual(fixture.local.personalizationChangedAt, timestamp)
    }

    func testChangeAfterSnapshotOrWithdrawalDefeatsLateResult() throws {
        let fixture = make(account: nil)
        let local = fixture.local
        let firstRevision = local.personalizationRevision
        XCTAssertTrue(local.setPersonalization(false, now: timestamp))
        XCTAssertFalse(local.acceptAccountPreference(off: false, revision: firstRevision))
        XCTAssertTrue(local.personalizationOffNow)
        let next = local.personalizationRevision
        try local.clearAll()
        XCTAssertFalse(local.acceptAccountPreference(off: true, revision: next))
        XCTAssertFalse(local.personalizationOffNow)
        XCTAssertNil(local.personalizationChangedAt)
        XCTAssertNil(fixture.local.guideClosedAt)
    }
}

extension PersonalizationLoginTests {
    func testOnlyMethodSurvivesLogoutAndNewPageUntilWithdrawal() async throws {
        let fixture = make(account: nil)
        XCTAssertNil(fixture.login.pageConfig(restricted: false).previousMethod)
        let body = try await logIn(fixture, off: nil)
        XCTAssertNil(body["last_login_method"])
        XCTAssertEqual(fixture.local.lastLoginMethod, .sms)
        let stored = try XCTUnwrap(fixture.localFile.read())
        XCTAssertFalse(stored.contains("13800138000"))
        XCTAssertFalse(stored.contains("123456"))
        XCTAssertFalse(stored.contains("account"))
        let reopened = MeLocalStore(file: fixture.localFile, pending: try XCTUnwrap(fixture.localFile.pendingFile))
        XCTAssertEqual(reopened.lastLoginMethod, .sms)
        let loggedOut = await fixture.login.logout()
        XCTAssertTrue(loggedOut)
        XCTAssertEqual(fixture.login.pageConfig(restricted: false).previousMethod, "sms")
        XCTAssertNil(fixture.login.pageConfig(restricted: true).previousMethod)
        try fixture.local.clearAll()
        XCTAssertNil(reopened.lastLoginMethod)
        XCTAssertNil(fixture.login.pageConfig(restricted: false).previousMethod)
    }

    func testRestrictedOrFailedLoginCannotChangePreviousMethod() async throws {
        let fixture = make(account: nil)
        XCTAssertTrue(fixture.local.rememberLoginMethod(.apple))
        script.fail("POST " + path, 20002)
        _ = await fixture.login.service.login(
            phone: "13800138000", code: "123456", consentAtMillis: 1, invite: "", restricted: false
        )
        XCTAssertEqual(fixture.local.lastLoginMethod, .apple)
        _ = try await logIn(fixture, off: nil, restricted: true)
        XCTAssertEqual(fixture.local.lastLoginMethod, .apple)
        let generation = fixture.client.sessionGeneration
        fixture.login.service.onLoginMethod?(generation, "bad")
        fixture.login.service.onLoginMethod?(generation &+ 1, "wechat")
        XCTAssertEqual(fixture.local.lastLoginMethod, .apple)
    }

    func testUnknownPersistedMethodIsNeverShownAndOtherPreferencesSurvive() throws {
        let fixture = make(account: nil)
        try fixture.localFile.write(#"{"last_login_method":"not-a-method","personalization_on":false}"#)
        XCTAssertNil(fixture.login.pageConfig(restricted: false).previousMethod)
        XCTAssertTrue(fixture.local.rememberLoginMethod(.wechat))
        XCTAssertEqual(fixture.login.pageConfig(restricted: false).previousMethod, "wechat")
        XCTAssertTrue(fixture.local.rememberLoginMethod(nil))
        XCTAssertNil(fixture.local.lastLoginMethod)
        XCTAssertFalse(fixture.local.personalizationOn)
    }
}
