#if DEBUG && !STAGING && targetEnvironment(simulator)
@testable import Couli
import Foundation
import Generated
import XCTest

final class DebugConformanceTransportTests: XCTestCase {
    private let switches = ["-CouliFakeLoginServer", "-CouliBridgeConformance", "-CouliConformanceOffline"]

    func testOfflineTransportRequiresAllThreeSwitches() {
        for missing in switches {
            let normal = DebugFakeLoginServer.protocolClasses(for: switches.filter { $0 != missing })
            XCTAssertEqual(normal.count, 1)
            XCTAssertTrue(normal.first === DebugFakeLoginServer.self)
        }
        let protocols = DebugFakeLoginServer.protocolClasses(for: switches)
        XCTAssertEqual(protocols.count, 2)
        XCTAssertTrue(protocols.last === DebugFakeLoginServer.self)
        XCTAssertFalse(protocols.first === DebugFakeLoginServer.self)
    }

    func testOfflineTransportOnlyInterceptsSelectedMethodAndPathPairs() throws {
        let protocols = DebugFakeLoginServer.protocolClasses(for: switches)
        let offline = try XCTUnwrap(protocols.first as? URLProtocol.Type)
        var matches: Set<String> = []
        for name in ["getMe", "issueH5Token", "createOrderClaim"] {
            let operation = try XCTUnwrap(ApiOperations.all[name])
            let url = try XCTUnwrap(URL(string: "https://couli.invalid" + operation.pathTemplate))
            var request = URLRequest(url: url)
            request.httpMethod = operation.method
            XCTAssertTrue(offline.canInit(with: request), name)
            matches.insert(operation.method + " " + operation.pathTemplate)
            request.httpMethod = "HEAD"
            XCTAssertFalse(offline.canInit(with: request), name)
            request.httpMethod = operation.method
            request.url = url.appendingPathComponent("sub")
            XCTAssertFalse(offline.canInit(with: request), name)
        }
        XCTAssertEqual(matches, ["GET /v1/me", "POST /v1/auth/h5-token", "POST /v1/orders/claims"])
        var registration = try URLRequest(url: XCTUnwrap(URL(string: "https://couli.invalid/v1/devices")))
        registration.httpMethod = "POST"
        XCTAssertFalse(offline.canInit(with: registration))
    }
}
#endif
