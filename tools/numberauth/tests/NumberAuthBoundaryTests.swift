import CoreGraphics
@testable import Couli
import Foundation
import Login
import XCTest

final class NumberAuthBoundaryTests: XCTestCase {
    private let terms = URL(string: "https://couliapp.com/legal/terms")!
    private let privacy = URL(string: "https://couliapp.com/legal/privacy")!
    private let versions = LegalVersions(privacy: 1, agreement: 2)

    func testDocumentsAndReleaseVersionsAreMandatory() {
        XCTAssertNotNil(NumberAuthInputs(applicationInfo: "fixture", versions: versions,
                                         agreement: terms, privacy: privacy))
        XCTAssertNil(NumberAuthInputs(applicationInfo: " \n", versions: versions,
                                      agreement: terms, privacy: privacy))
        XCTAssertNil(NumberAuthInputs(applicationInfo: "fixture", versions: .init(privacy: 0, agreement: 2),
                                      agreement: terms, privacy: privacy))
        XCTAssertNil(NumberAuthInputs(applicationInfo: "fixture", versions: .init(privacy: 2, agreement: 0),
                                      agreement: terms, privacy: privacy))
        XCTAssertNil(NumberAuthInputs(applicationInfo: "fixture", versions: versions,
                                      agreement: terms, privacy: terms))
    }

    func testOnlyApprovedFirstPartyHTTPSDocumentsAreUsed() throws {
        for draft in ["http://couliapp.com/terms", "https://draft.invalid/terms", "https://www.couliapp.com/",
                      "https://couliapp.com/terms?ref=1", "https://couliapp.com/terms#section",
                      "https://h5.couliapp.com:123/terms", "https://couliapp.com/../terms"] {
            let doc = try XCTUnwrap(URL(string: draft))
            XCTAssertNil(NumberAuthInputs(applicationInfo: "fixture", versions: versions,
                                          agreement: doc, privacy: privacy))
            XCTAssertNil(NumberAuthInputs(applicationInfo: "fixture", versions: versions,
                                          agreement: terms, privacy: doc))
        }
    }

    func testNoPhoneOrLoggingFieldsReachTheBusinessLayer() {
        let event = NumberAuthEvent(["resultCode": 600000, "token": "opaque", "number": "masked",
                                     "isChecked": true, "msg": "ignored", "requestId": "ignored"])
        XCTAssertEqual(Set(event.reply.keys), ["resultCode", "token"])
        XCTAssertEqual(event.code, "600000")
        XCTAssertEqual(event.token, "opaque")
        for code in ["600001", "700001", "700009", "600015", ""] {
            let other = NumberAuthEvent(["resultCode": code, "token": "ignored", "isChecked": true])
            XCTAssertEqual(Set(other.reply.keys), ["resultCode"])
        }
    }

    func testOnlyBooleanCheckboxEventsAreForwarded() {
        for code in ["700002", "700003"] {
            for checked in [false, true] {
                let event = NumberAuthEvent(["resultCode": code, "isChecked": checked, "token": "ignored"])
                XCTAssertEqual(event.checked, checked)
                XCTAssertNil(event.token)
            }
            for invalid in [1, "true", NSNull()] as [Any] {
                XCTAssertNil(NumberAuthEvent(["resultCode": code, "isChecked": invalid]).checked)
            }
        }
    }

    func testInviteDoesNotCoverOperatorControlsOnShortOrLargeTypeScreens() throws {
        let controls = [CGRect(x: 22, y: 192, width: 250, height: 47),
                        CGRect(x: 100, y: 266, width: 175, height: 44)]
        let layout = NumberAuthLayout(bounds: CGRect(x: 0, y: 0, width: 375, height: 600),
                                      reserved: controls, privacy: CGRect(x: 10, y: 481, width: 355, height: 80))
        let banner = try XCTUnwrap(layout.placement(for: 71.8, margin: 16))
        XCTAssertEqual(banner, CGRect(x: 16, y: 326, width: 343, height: 72))
        XCTAssertFalse(layout.privacy.intersects(banner))
        XCTAssertNil(layout.placement(for: 145, margin: 16))
        XCTAssertNil(layout.placement(for: .nan, margin: 16))
        XCTAssertNil(layout.placement(for: 40, margin: 250))
    }
}
