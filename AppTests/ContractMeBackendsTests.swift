@testable import Couli
import CouliNetwork
import Foundation
import MeCore
import XCTest

/// 改昵称、通知设置的真实接口（契约 updateMe、getNotificationSettings、updateNotificationSettings）：经真实 ApiClient 对本地假服务。
@MainActor
final class ContractMeBackendsTests: MeTestCase {
    private static let notify = "/v1/me/notification-settings"
    private static let saved = #"{"service_push":true,"subscription_push":false,"marketing_push":true}"#

    private func page(_ result: ApiResult) -> String? {
        guard case let .success(data, _, _) = result else { return nil }
        return data.flatMap { String(bytes: $0, encoding: .utf8) }
    }

    private func reject(_ result: ApiResult) -> String? {
        guard case let .localReject(reason) = result else { return nil }
        return reason
    }

    func testNicknameSendsOnlyTheNicknameAndReturnsErrorsUntouched() async throws {
        let fixture = make()
        let backend = ContractNicknameBackend(api: fixture.client)
        let owner = fixture.network.ownershipNow()
        script.ok("PATCH /v1/me", "{}")
        let ok = await backend.save(nickname: "小狸", owner: owner, allowed: { true })
        XCTAssertEqual(page(ok), "{}", "\(ok)")
        let sent = try XCTUnwrap(requests("PATCH", "/v1/me").first)
        XCTAssertEqual(sent.json as? [String: String], ["nickname": "小狸"])
        XCTAssertEqual(sent.header("Authorization"), "Bearer at-user-a")

        script.fail("PATCH /v1/me", 30415)
        let full = await backend.save(nickname: "小狸", owner: owner, allowed: { true })
        guard case let .failure(code, _, _, _, _, _) = full else { return XCTFail("\(full)") }
        XCTAssertEqual(code, 30415)
        XCTAssertEqual(requests("PATCH", "/v1/me").count, 2, "写接口不自动重发")
    }

    func testNicknameIsNotSentWhenBlockedOrAfterTheAccountChanged() async throws {
        let fixture = make()
        let backend = ContractNicknameBackend(api: fixture.client)
        let owner = fixture.network.ownershipNow()
        let blocked = await backend.save(nickname: "小狸", owner: owner, allowed: { false })
        XCTAssertEqual(reject(blocked), LocalRejectReason.sendBlocked)
        let nobody = await backend.save(nickname: "小狸", owner: nil, allowed: { true })
        XCTAssertNotNil(reject(nobody))
        try fixture.switchAccount(to: "user-b")
        let switched = await backend.save(nickname: "小狸", owner: owner, allowed: { true })
        XCTAssertNotNil(reject(switched))
        XCTAssertTrue(requests("PATCH", "/v1/me").isEmpty)
    }

    /// PUT 整体替换：页面只管服务类，另外两个按读到的原样送回。
    func testNotifyKeepsTheTwoHiddenSwitches() async {
        let fixture = make()
        let backend = ContractNotifyBackend(api: fixture.client)
        let owner = fixture.network.ownershipNow()
        script.ok("GET " + Self.notify, Self.saved)
        script.ok("PUT " + Self.notify, #"{"service_push":false,"subscription_push":false,"marketing_push":true}"#)
        let read = await backend.get(owner: owner, allowed: { true })
        XCTAssertEqual(page(read), #"{"service":true}"#)
        let written = await backend.put(service: false, owner: owner, allowed: { true })
        XCTAssertEqual(page(written), #"{"service":false}"#)
        XCTAssertEqual(
            requests("PUT", Self.notify).first?.json as? [String: Bool],
            ["service_push": false, "subscription_push": false, "marketing_push": true]
        )
    }

    /// 没读到过、读到坏数据、换了账号：都不写，不拿猜的值覆盖另外两个开关。
    func testNotifyNeverWritesGuessedSwitches() async throws {
        let fixture = make()
        let backend = ContractNotifyBackend(api: fixture.client)
        let owner = fixture.network.ownershipNow()
        let early = await backend.put(service: false, owner: owner, allowed: { true })
        XCTAssertEqual(reject(early), LocalRejectReason.invalidCall)
        for bad in [#"{"service_push":true}"#, #"{"service_push":1,"subscription_push":true,"marketing_push":true}"#] {
            script.ok("GET " + Self.notify, bad)
            let read = await backend.get(owner: owner, allowed: { true })
            XCTAssertEqual(page(read), "{}", "坏数据按加载失败：\(bad)")
        }
        script.ok("GET " + Self.notify, Self.saved)
        _ = await backend.get(owner: owner, allowed: { true })
        try fixture.switchAccount(to: "user-b")
        let other = await backend.put(service: false, owner: fixture.network.ownershipNow(), allowed: { true })
        XCTAssertEqual(reject(other), LocalRejectReason.invalidCall)
        XCTAssertTrue(requests("PUT", Self.notify).isEmpty)
    }

    /// 切换后马上离开再进来：新页面的读取等这次写入结束才发出。
    func testNotifyReadWaitsForTheWriteInFlight() async throws {
        let fixture = make()
        let backend = ContractNotifyBackend(api: fixture.client)
        let owner = fixture.network.ownershipNow()
        script.ok("GET " + Self.notify, Self.saved)
        _ = await backend.get(owner: owner, allowed: { true })
        script.on("PUT " + Self.notify, .hold)
        let write = Task { await backend.put(service: false, owner: owner, allowed: { true }) }
        await waitUntil("写入没发出") { !WalletStubProtocol.heldIds.isEmpty }
        let read = Task { await backend.get(owner: owner, allowed: { true }) }
        await settle(50)
        XCTAssertEqual(requests("GET", Self.notify).count, 1, "写入没结束，读取先不发")
        let after = #"{"service_push":false,"subscription_push":false,"marketing_push":true}"#
        script.ok("GET " + Self.notify, after)
        WalletStubProtocol.release(try XCTUnwrap(WalletStubProtocol.heldIds.first),
                                   with: .envelope(code: 0, data: after, headers: [:]))
        _ = await write.value
        let fresh = await read.value
        XCTAssertEqual(page(fresh), #"{"service":false}"#)
        XCTAssertEqual(requests("GET", Self.notify).count, 2)
    }

    /// 没开本机假服务时用真实接口。
    func testFakeBackendsNeedTheFakeServer() {
        XCTAssertNil(DebugFakeMe.backends(arguments: []))
    }
}
