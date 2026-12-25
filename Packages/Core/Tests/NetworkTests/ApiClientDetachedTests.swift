import Foundation
@testable import Network
import Session
import XCTest

/// 后台单次发送（埋点上报）：带对身份，失败时不动会话、不刷新、不导航。全部对 URLProtocol 本地假服务。
final class ApiClientDetachedTests: XCTestCase {
    private static let events = ApiCall(operationId: "ingestEvents", body: "{\"events\":[]}")
    private static let path = "/v1/events"

    private func guest(_ harness: Harness) -> DetachedOwner {
        .guest(epoch: harness.client.invalidationTicket)
    }

    private func member(_ harness: Harness) -> DetachedOwner {
        .member(harness.client.currentOwnership(credentialsReadable: true))
    }

    private func send(_ harness: Harness, _ owner: DetachedOwner) async -> ApiResult {
        await harness.client.sendDetached(Self.events, as: owner, isValid: { true })
    }

    func testMemberSendsItsTokenAndGuestNeverDoes() async {
        let harness = makeHarness()
        StubURLProtocol.install { _ in ok() }
        let asMember = await send(harness, member(harness))
        let asGuest = await send(harness, guest(harness))
        XCTAssertTrue(asMember.isSuccess, "\(asMember)")
        XCTAssertTrue(asGuest.isSuccess, "\(asGuest)")
        let sent = StubURLProtocol.requests(path: Self.path)
        XCTAssertEqual(sent.map { $0.header("Authorization") }, ["Bearer access-1", nil], "已登录时游客批次也不带令牌")
        XCTAssertEqual(sent.compactMap { $0.header("X-Device-Id") }.count, 2)
    }

    func testMemberIsNotSentAfterTheAccountChanged() async {
        let harness = makeHarness()
        StubURLProtocol.install { _ in ok() }
        let owner = member(harness)
        harness.client.signOut()
        let result = await send(harness, owner)
        XCTAssertNotNil(result.rejectReason)
        XCTAssertTrue(StubURLProtocol.requests.isEmpty)
    }

    func testNothingIsSentWithoutDeviceOrConsent() async {
        let noDevice = makeHarness(device: UnregisteredDevice())
        StubURLProtocol.install { _ in ok() }
        let missing = await send(noDevice, guest(noDevice))
        XCTAssertEqual(missing.rejectReason, LocalRejectReason.deviceNotReady)

        let basic = makeHarness()
        basic.state.set(privacy: PrivacyRaw.basic)
        let denied = await send(basic, guest(basic))
        XCTAssertEqual(denied.rejectReason, LocalRejectReason.basicModeDenied)

        let withdrawn = makeHarness()
        let owner = guest(withdrawn)
        withdrawn.client.invalidateSessions()
        let cancelled = await send(withdrawn, owner)
        XCTAssertEqual(cancelled.rejectReason, LocalRejectReason.callCancelled)
        XCTAssertTrue(StubURLProtocol.requests.isEmpty)
    }

    /// 令牌过期、会话失效、设备被拒、受限账号：都只算这一次失败。
    func testErrorsNeverTouchTheSessionOrNavigate() async {
        for code in [10001, 10002, 10402, 10404, 10006, 20001, 50001] {
            for asGuest in [false, true] {
                let harness = makeHarness()
                StubURLProtocol.install { _ in fail(code) }
                let result = await send(harness, asGuest ? guest(harness) : member(harness))
                XCTAssertEqual(result.effect?.kind, .genericError, "\(code)：\(result)")
                XCTAssertNil(result.effect?.route, "\(code)")
                XCTAssertEqual(StubURLProtocol.requests.map(\.path), [Self.path], "\(code)：只发一次、不刷新")
                XCTAssertEqual(harness.client.refreshCalls, 0)
                XCTAssertEqual(harness.tokens.accessToken, "access-1", "\(code)：不动会话")
            }
        }
    }

    func testOnlyOptionalLoginOperationsAreAccepted() async {
        let harness = makeHarness()
        StubURLProtocol.install { _ in ok() }
        let result = await harness.client.sendDetached(
            ApiCall(operationId: "getNotificationSettings"), as: guest(harness), isValid: { true }
        )
        XCTAssertEqual(result.rejectReason, LocalRejectReason.invalidCall)
        XCTAssertTrue(StubURLProtocol.requests.isEmpty)
    }
}
