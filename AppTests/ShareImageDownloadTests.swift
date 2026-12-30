@testable import Couli
import Foundation
import Trade
import XCTest

final class ShareImageDownloadTests: XCTestCase {
    func testURLAndSession() throws {
        for raw in ["http://media.couli.invalid/image.png", "https://name@media.couli.invalid/image.png",
                    "https://media.couli.invalid:8443/image.png", "file:///foo.png"] {
            XCTAssertFalse(try ShareImageDownload.acceptable(XCTUnwrap(URL(string: raw))))
        }
        let url = try XCTUnwrap(URL(string: "https://media.couli.invalid:443/image.png"))
        XCTAssertTrue(ShareImageDownload.acceptable(url))
        let config = ShareImageDownload.sessionConfig(timeout: 12)
        XCTAssertNil(config.urlCache)
        XCTAssertNil(config.urlCredentialStorage)
        XCTAssertNil(config.httpCookieStorage)
        XCTAssertFalse(config.httpShouldSetCookies)
        XCTAssertEqual(config.timeoutIntervalForResource, 12)
    }

    func testRefuseRedirectedNonImageOversizedAndErrorResponses() throws {
        let expected = try XCTUnwrap(URL(string: "https://media.couli.invalid/i.png"))
        let other = try XCTUnwrap(URL(string: "https://media.couli.invalid/j.png"))
        func check(_ url: URL, _ status: Int = 200, _ type: String = "image/png", _ bytes: Int = 32) throws -> String {
            let response = try XCTUnwrap(HTTPURLResponse(url: url, statusCode: status, httpVersion: "HTTP/1.1",
                                                         headerFields: [
                                                             "Content-Type": type,
                                                             "Content-Length": "\(bytes)",
                                                         ]))
            return try ShareImageDownload.check(response, url: expected, limit: 32)
        }
        XCTAssertEqual(try check(expected), "image/png")
        XCTAssertThrowsError(try check(other))
        XCTAssertThrowsError(try check(expected, 302))
        XCTAssertThrowsError(try check(expected, 404))
        XCTAssertThrowsError(try check(expected, 200, "image/svg+xml")) {
            XCTAssertEqual($0 as? ShareImageIssue, .unsupportedType)
        }
        XCTAssertThrowsError(try check(expected, 200, "image/png", 33)) {
            XCTAssertEqual($0 as? ShareImageIssue, .tooLarge)
        }
    }

    func testEveryImageCheckedAgainstBytesAndDecoder() {
        let data = DebugFakeShareFixtures.redCircle
        XCTAssertNoThrow(try ShareImageDownload.validate(data, mime: "image/png"))
        XCTAssertThrowsError(try ShareImageDownload.validate(data, mime: "image/jpeg")) {
            XCTAssertEqual($0 as? ShareImageIssue, .unsupportedType)
        }
        XCTAssertThrowsError(try ShareImageDownload.validate(data, mime: "image/png", limit: data.count - 1)) {
            XCTAssertEqual($0 as? ShareImageIssue, .tooLarge)
        }
        XCTAssertThrowsError(try ShareImageDownload.validate(data.prefix(24), mime: "image/png"))
        XCTAssertThrowsError(try ShareImageDownload.validate(Data("not an image".utf8), mime: "image/png"))
    }
}
