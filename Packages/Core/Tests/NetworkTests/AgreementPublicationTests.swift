import CryptoKit
import Foundation
@testable import Network
import XCTest

final class AgreementPublicationTests: XCTestCase {
    private let body = #"{"type":"doc","content":[{"type":"paragraph","content":[{"type":"text","text":"测试"}]}]}"#

    private func install(type: String = "privacy", metadata: [String: Any] = [:], article: [String: Any] = [:]) throws {
        let checksum = SHA256.hash(data: Data(body.utf8)).map { String(format: "%02x", $0) }.joined()
        let data: [String: Any] = [
            "type": type, "version": 8, "article_id": "article-1", "article_version": 6, "text_sha256": checksum,
        ]
        let page: [String: Any] = ["article_id": "article-1", "version": 6, "category": "agreement", "body": body]
        let meta = try JSONSerialization.data(withJSONObject: data.merging(metadata) { _, new in new })
        let full = try JSONSerialization.data(withJSONObject: page.merging(article) { _, new in new })
        StubURLProtocol.install { request in
            ok(String(data: request.path.hasPrefix("/v1/articles/") ? full : meta, encoding: .utf8) ?? "")
        }
    }

    func testReadKnownAgreementWithNoIdentifiersInAnyPrivacyState() async throws {
        for type in AgreementPublication.types {
            for privacy in [PrivacyRaw.undecided, PrivacyRaw.basic, PrivacyRaw.full] {
                let harness = makeHarness()
                harness.state.set(privacy: privacy)
                try install(type: type)
                let result = await harness.client.currentAgreement(type: type)
                XCTAssertEqual(result?.metadata.version, 8)
                XCTAssertEqual(result?.body, body)
                let calls = StubURLProtocol.requests
                XCTAssertEqual(calls.map(\.path), ["/v1/agreements/\(type)", "/v1/articles/article-1"])
                XCTAssertEqual(calls.last?.query, "version=6")
                for call in calls {
                    XCTAssertNil(call.header("Authorization"))
                    XCTAssertNil(call.header("X-Device-Id"))
                    XCTAssertNil(call.header("X-Sign"))
                    XCTAssertNil(call.header("Cookie"))
                    XCTAssertNotNil(call.header("X-Trace-Id"))
                }
            }
        }
    }

    func testOtherTypesUnsettledEnvironmentAndArbitraryArticlesRemainBlocked() async throws {
        let harness = makeHarness()
        try install()
        harness.state.set(privacy: PrivacyRaw.undecided, settled: false)
        let blocked = await harness.client.currentAgreement(type: "privacy")
        XCTAssertNil(blocked)
        harness.state.set(settled: true)
        for kind in ["unknown", "labor_agreement", "privacy?version=7", "agreement/extra", ""] {
            let result = await harness.client.currentAgreement(type: kind)
            XCTAssertNil(result)
        }
        let direct = await harness.client.send(ApiCall(
            operationId: "getArticle",
            pathParams: ["article_id": "article-1"]
        ))
        XCTAssertEqual(direct, .localReject(reason: LocalRejectReason.basicModeDenied))
        XCTAssertTrue(StubURLProtocol.requests.isEmpty)
    }

    func testInvalidMetadataCannotSelectAnArticle() async throws {
        let harness = makeHarness()
        let invalid: [[String: Any]] = [
            ["article_id": "a?x=1"], ["article_id": "x\n"], ["type": "agreement"], ["version": 0],
            ["article_version": -3], ["article_version": "5"], ["version": true], ["text_sha256": "bad"],
        ]
        for entry in invalid {
            try install(metadata: entry)
            let result = await harness.client.currentAgreement(type: "privacy")
            XCTAssertNil(result)
            XCTAssertEqual(StubURLProtocol.requests.count, 1)
        }
    }

    func testRejectMismatchedCategoryIdentityVersionAndBody() async throws {
        let harness = makeHarness()
        let invalid: [[String: Any]] = [
            ["article_id": "another"], ["category": "help"], ["version": 5], ["body": body + " "], ["body": ""],
        ]
        for entry in invalid {
            try install(article: entry)
            let result = await harness.client.currentAgreement(type: "privacy")
            XCTAssertNil(result)
            XCTAssertEqual(StubURLProtocol.requests.count, 2)
        }
    }

    func testInvalidationBetweenMetadataAndTextDoesNotReadAcrossEnvironments() async {
        let harness = makeHarness()
        StubURLProtocol.install { _ in .hold("agreement") }
        let reading = Task { await harness.client.currentAgreement(type: "privacy") }
        for _ in 0..<250 {
            if !StubURLProtocol.requests.isEmpty {
                break
            }
            try? await Task.sleep(for: .milliseconds(4))
        }
        harness.client.invalidateSessions()
        let hash = String(repeating: "0", count: 64)
        StubURLProtocol.release("agreement", with: ok(
            #"{"type":"privacy","version":5,"article_id":"a","article_version":1,"text_sha256":"\#(hash)"}"#
        ))
        let result = await reading.value
        XCTAssertNil(result)
        XCTAssertEqual(StubURLProtocol.requests.count, 1)
    }
}
