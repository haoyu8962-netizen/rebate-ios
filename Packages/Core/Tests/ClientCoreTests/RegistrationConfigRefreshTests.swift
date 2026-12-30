import ClientCore
import CouliNetwork
import Foundation
import XCTest

/// 首次配置断网后，首次完成的设备注册是一次可用的联网信号。只借这一次机会，不改变其他刷新来源。
final class RegistrationConfigRefreshTests: XCTestCase {
    private final class Fixture {
        let file = MemoryFile()
        var calls: [(etag: String?, done: (ConfigReply) -> Void)] = []
        lazy var store = ConfigStore(
            readFile: file.read, writeFile: file.write,
            fetcher: { [weak self] etag, done in self?.calls.append((etag, done)) },
            clock: { 1000 }, bundled: #"{"features":{"search_status":{}}}"#
        )

        init() {
            store.onColdStart()
        }

        func registered() {
            store.deviceRegistered { true }
        }
    }

    private func transport(_ kind: String, status: Int? = nil, meta: Int? = nil) -> ConfigReply {
        ConfigReply.from(
            .transportFailure(kind: kind, httpStatus: status, idempotencyKey: nil, pendingKeyUnknown: false),
            meta: ApiResponseMeta(httpStatus: meta ?? status, headers: [:])
        )
    }

    private func platform(_ value: String) -> ConfigReply {
        ConfigReply(kindRaw: ConfigReply.ok, bodyJson: """
        {"features":{"search_status":{"taobao":"\(value)"}}}
        """, etag: "sample")
    }

    func testRegistrationAfterDisconnectedColdStartRefreshesVisiblePlatform() throws {
        let fixture = Fixture()
        fixture.calls[0].done(transport("disconnect"))
        XCTAssertEqual(fixture.store.appliedFetchId, 0)
        XCTAssertEqual(fixture.store.sourceRaw, ConfigStore.sourceBundled)
        XCTAssertFalse(fixture.store.allowsTransactions)
        var changes = 0
        let token = fixture.store.observe { _ in changes += 1 }
        defer { token.cancel() }
        fixture.registered()
        XCTAssertEqual(fixture.calls.count, 2)
        try XCTUnwrap(fixture.calls.last).done(platform("on"))
        XCTAssertEqual(changes, 1)
        XCTAssertEqual(fixture.store.confirmedSearchStatus?["taobao"] as? String, "on")
        XCTAssertEqual(fixture.store.appliedFetchId, 2)
        XCTAssertEqual(fixture.file.writes, 1)
    }

    func testRegistrationBeforeTimeoutMergesWithExistingExplicitRefresh() {
        let fixture = Fixture()
        fixture.registered()
        fixture.registered()
        fixture.store.requestFresh()
        XCTAssertEqual(fixture.calls.count, 1)
        fixture.calls[0].done(transport("timeout"))
        XCTAssertEqual(fixture.calls.count, 2)
        fixture.calls.last?.done(platform("off"))
        XCTAssertEqual(fixture.calls.count, 2)
        XCTAssertEqual(fixture.store.confirmedSearchStatus?["taobao"] as? String, "off")
    }

    func testTimeoutAfterRegistrationRetriesOnceEvenWithDuplicateSignals() {
        let fixture = Fixture()
        fixture.registered()
        XCTAssertEqual(fixture.calls.count, 1)
        fixture.calls[0].done(transport("timeout"))
        XCTAssertEqual(fixture.calls.count, 2)
        fixture.registered()
        fixture.calls.last?.done(transport("disconnect"))
        fixture.registered()
        XCTAssertEqual(fixture.calls.count, 2)
        XCTAssertEqual(fixture.file.writes, 0)
        fixture.store.onForeground()
        XCTAssertEqual(fixture.calls.count, 3, "正常的回前台刷新不能被吞掉")
    }

    func testNoRefreshForConfirmedOffBusinessFailureHTTPResponseOrCancellation() {
        let replies = [
            platform("off"), ConfigReply(kindRaw: ConfigReply.failure, bodyJson: nil, etag: nil),
            ConfigReply(kindRaw: ConfigReply.ok, bodyJson: "bad json", etag: nil),
            transport("cancelled"), transport("no_envelope", status: 503), transport("timeout", status: 429),
            transport("disconnect", meta: 429), transport("no_envelope", status: 304),
            ConfigReply.from(.localReject(reason: LocalRejectReason.deviceNotReady),
                             meta: ApiResponseMeta(httpStatus: nil, headers: [:])),
        ]
        for reply in replies {
            for early in [true, false] {
                let fixture = Fixture()
                if early {
                    fixture.registered()
                }
                fixture.calls[0].done(reply)
                if !early {
                    fixture.registered()
                }
                XCTAssertEqual(fixture.calls.count, 1, "\(reply.kindRaw) \(early)")
            }
        }
    }

    func testRegistrationCannotReviveOldFailureAfterLaterSuccessfulFetch() {
        let fixture = Fixture()
        fixture.calls[0].done(transport("disconnect"))
        fixture.store.requestFresh()
        fixture.calls.last?.done(platform("off"))
        fixture.registered()
        XCTAssertEqual(fixture.calls.count, 2)
        XCTAssertEqual(fixture.store.confirmedSearchStatus?["taobao"] as? String, "off")
    }

    func testLossOfEligibilityWhileInFlightDiscardsQueuedRecovery() {
        let fixture = Fixture()
        var permitted = true
        fixture.store.deviceRegistered { permitted }
        permitted = false
        fixture.calls[0].done(transport("disconnect"))
        XCTAssertEqual(fixture.calls.count, 1)
    }

    func testInvalidSignalDoesNotSpendOrTriggerRecovery() {
        let fixture = Fixture()
        fixture.calls[0].done(transport("disconnect"))
        fixture.store.deviceRegistered { false }
        XCTAssertEqual(fixture.calls.count, 1)
        fixture.registered()
        XCTAssertEqual(fixture.calls.count, 2)
    }

    func testEnvironmentSwitchDropsLateRecoveryAndAllowsNewRegistration() throws {
        let fixture = Fixture()
        fixture.registered()
        try fixture.store.clearForEnvironmentSwitch()
        fixture.store.onColdStart()
        fixture.calls[0].done(transport("disconnect"))
        fixture.calls.last?.done(transport("timeout"))
        XCTAssertEqual(fixture.calls.count, 2)
        fixture.registered()
        XCTAssertEqual(fixture.calls.count, 3)
        fixture.calls.last?.done(platform("off"))
        XCTAssertEqual(fixture.store.appliedFetchId, 3)
    }

    func testExistingLKGUsesETagAndOnlyServerConfirmationAdvancesRevision() {
        let fixture = Fixture()
        fixture.calls[0].done(platform("on"))
        fixture.store.onForeground()
        fixture.calls.last?.done(transport("disconnect"))
        XCTAssertEqual(fixture.store.appliedFetchId, 1)
        fixture.registered()
        XCTAssertEqual(fixture.calls.count, 3)
        XCTAssertEqual(fixture.calls.last?.etag, "sample")
        fixture.calls.last?.done(ConfigReply(kindRaw: ConfigReply.notModified, bodyJson: nil, etag: "sample"))
        XCTAssertEqual(fixture.store.appliedFetchId, 3)
        XCTAssertEqual(fixture.store.confirmedSearchStatus?["taobao"] as? String, "on")
    }
}
