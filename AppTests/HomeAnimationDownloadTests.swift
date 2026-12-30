@testable import Couli
import Foundation
import HomeCore
import XCTest

final class HomeAnimationDownloadTests: XCTestCase {
    func testIsolatedEphemeralSession() {
        let config = HomeAnimationDownload.configuration()
        XCTAssertNil(config.urlCredentialStorage)
        XCTAssertNil(config.httpCookieStorage)
        XCTAssertFalse(config.httpShouldSetCookies)
        XCTAssertNil(config.urlCache)
        XCTAssertLessThanOrEqual(config.timeoutIntervalForResource, 8)
    }

    func testPolicyHonorsHTTPStatusFinalURLBodyLimitAndCacheDirectives() throws {
        let requested = try XCTUnwrap(URL(string: "https://img.example.test/main.json"))
        let redirected = requested.deletingLastPathComponent().appendingPathComponent("else.json")
        func policy(_ url: URL, status: Int = 200, length: Int = 16, control: String = "") throws -> URLCache
            .StoragePolicy? {
            let response = try XCTUnwrap(HTTPURLResponse(
                url: url, statusCode: status, httpVersion: "HTTP/1.1",
                headerFields: ["Content-Length": "\(length)", "Cache-Control": control]
            ))
            return HomeAnimationDownload.storagePolicy(response, for: requested)
        }
        XCTAssertNil(try policy(redirected))
        for status in [204, 206, 301, 302, 400, 404, 500] {
            XCTAssertNil(try policy(requested, status: status))
        }
        XCTAssertNil(try policy(requested, length: HomePopupAnimation.maxBytes + 1))
        XCTAssertEqual(try policy(requested, length: HomePopupAnimation.maxBytes), .allowed)
        XCTAssertEqual(try policy(requested, control: "public, max-age=86400, immutable"), .allowed)
        for control in ["NO-store", "private, max-age=5", "No-cache", "max-age = 0", "max-age=\"0\""] {
            XCTAssertEqual(try policy(requested, control: control), .notAllowed, control)
        }
    }
}
