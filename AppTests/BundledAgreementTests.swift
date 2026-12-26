@testable import Couli
import Foundation
import Router
import XCTest

@MainActor
final class BundledAgreementTests: XCTestCase {
    func testAllFourDocumentsAreDistinctAndConsentVersionComesFromPrivacyCopy() throws {
        let bundle = try XCTUnwrap(BundledAgreements.current)
        XCTAssertEqual(Set(bundle.documents.map(\.type)), Set(AgreementLink.allCases.map(\.agreementType)))
        XCTAssertEqual(Set(bundle.documents.map(\.title)).count, 4)
        let privacy = try XCTUnwrap(bundle.document(type: "privacy"))
        XCTAssertEqual(String(privacy.version), BundledLegal.privacyPolicyVersion)
        for link in AgreementLink.allCases {
            let page = RouteDestination(route: "Agreement", params: ["type": .string(link.agreementType)])
            let value = try XCTUnwrap(bundle.localCopy(for: page, legal: nil, trusted: false))
            XCTAssertTrue(value.blocks.contains { !$0.text.isEmpty && $0.style != .heading })
            XCTAssertEqual(value.type, link.agreementType)
            XCTAssertEqual(link.title, "《" + value.title + "》")
        }
    }

    func testExplicitVersionsAreExactAndLaborIsNeverSubstituted() throws {
        let bundle = try XCTUnwrap(BundledAgreements.current)
        let version = try XCTUnwrap(bundle.document(type: "agreement")?.version)
        func lookup(_ type: String, _ revision: JSONValue) -> BundledAgreement? {
            let page = RouteDestination(route: "Agreement", params: ["type": .string(type), "version": revision])
            return bundle.localCopy(for: page, legal: nil, trusted: false)
        }
        XCTAssertEqual(lookup("agreement", .integer(Int64(version)))?.version, version)
        XCTAssertNil(lookup("agreement", .integer(Int64(version) + 1)))
        XCTAssertNil(lookup("agreement", .string(String(version))))
        XCTAssertNil(lookup("labor_agreement", .integer(1)))
        XCTAssertNil(bundle.localCopy(for: RouteDestination(route: "Help"), legal: nil, trusted: false))
    }

    func testNewerVerifiedPolicyUsesOnlineRouteInsteadOfCallingOldCopyCurrent() throws {
        let bundle = try XCTUnwrap(BundledAgreements.current)
        let page = RouteDestination(route: "Agreement", params: ["type": .string("privacy")])
        let version = try XCTUnwrap(bundle.document(type: "privacy")?.version)
        let legal = #"{"privacy":{"version":\#(Int64(version) + 1)}}"#
        XCTAssertNil(bundle.localCopy(for: page, legal: legal, trusted: true))
        XCTAssertNotNil(bundle.localCopy(for: page, legal: legal, trusted: false))
        XCTAssertNotNil(bundle.localCopy(for: page, legal: "{}", trusted: false))
    }

    func testInvalidMissingDuplicatedAndUnverifiedRecordsFailClosed() throws {
        let url = try XCTUnwrap(Bundle.main.url(forResource: "BundledAgreements", withExtension: "json"))
        let data = try Data(contentsOf: url)
        var values = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        var documents = try XCTUnwrap(values["documents"] as? [[String: Any]])
        func decode(_ rows: [[String: Any]]) throws -> BundledAgreements? {
            values["documents"] = rows
            return try BundledAgreements.decode(JSONSerialization.data(withJSONObject: values))
        }
        XCTAssertNil(try decode(Array(documents.dropLast())))
        XCTAssertNil(try decode(Array(documents.dropLast()) + [documents[0]]))
        values["status"] = "published"
        documents[0]["textSHA256"] = nil
        XCTAssertNil(try decode(documents))
        values["status"] = "review_draft"
        documents[0]["blocks"] = []
        XCTAssertNil(try decode(documents))
        XCTAssertNil(BundledAgreements.decode(Data("{}".utf8)))
    }
}
