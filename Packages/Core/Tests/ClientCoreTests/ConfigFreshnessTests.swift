import ClientCore
import Foundation
import XCTest

final class ConfigFreshnessTests: XCTestCase {
    private final class Harness {
        var now: Int64 = 1_000_000_000
        var file = MemoryFile()
        var lastEtag: String?
        var finish: ((ConfigReply) -> Void)?

        func makeStore() -> ConfigStore {
            ConfigStore(
                readFile: file.read, writeFile: file.write,
                fetcher: { [weak self] etag, done in
                    self?.lastEtag = etag
                    self?.finish = done
                },
                clock: { [weak self] in self?.now ?? 0 },
                bundled: #"{"features":{"platform_status":{"jd":"on"}}}"#
            )
        }

        func accept(_ seconds: String? = "2", etag: String? = "tag") {
            let age = seconds.map { #""lkg_max_age_sec":\#($0),"# } ?? ""
            let body = """
            {\(age)"features":{"platform_status":{"jd":"on"},"search_status":{"jd":"on"}}}
            """
            finish?(ConfigReply(kindRaw: ConfigReply.ok, bodyJson: body, etag: etag))
        }

        func confirm(_ etag: String? = "tag") {
            finish?(ConfigReply(kindRaw: ConfigReply.notModified, bodyJson: nil, etag: etag))
        }

        func fail() {
            finish?(ConfigReply(kindRaw: ConfigReply.failure, bodyJson: nil, etag: nil))
        }
    }

    func testOnlyReadOnlyUntilFirstFetchThenExpiresStrictlyAfterAdvertisedTime() throws {
        let harness = Harness()
        let store = harness.makeStore()
        XCTAssertFalse(store.allowsTransactions)
        store.onColdStart()
        harness.accept()
        XCTAssertEqual(store.freshForMillis, 2001)
        harness.now += 2000
        XCTAssertTrue(store.allowsTransactions)
        XCTAssertEqual(store.freshForMillis, 1)
        var states: [Bool] = []
        let token = store.observe { states.append($0.allowsTransactions) }
        harness.now += 1
        XCTAssertFalse(store.allowsTransactions)
        store.onForeground()
        harness.fail()
        store.refreshFreshness()
        XCTAssertEqual(states, [false])
        XCTAssertEqual(store.searchStatus(platform: "jd"), "on")
        XCTAssertEqual(store.appliedFetchId, 1)
        XCTAssertEqual(harness.file.writes, 1)
        harness.now -= 5
        XCTAssertFalse(store.allowsTransactions)
        store.requestFresh()
        harness.accept("5")
        XCTAssertEqual(states, [false, true])
        XCTAssertEqual(store.freshForMillis, 5001)
        try store.clearForEnvironmentSwitch()
        XCTAssertFalse(store.allowsTransactions)
        XCTAssertNil(harness.file.value)
        token.cancel()
    }

    func test304RenewsCorrespondingDiskLayerButFailuresAndWrongValidatorsDoNot() {
        let harness = Harness()
        let first = harness.makeStore()
        first.onColdStart()
        harness.accept()
        harness.now += 5000
        let store = harness.makeStore()
        store.onColdStart()
        harness.fail()
        XCTAssertFalse(store.allowsTransactions)
        XCTAssertEqual(store.sourceRaw, ConfigStore.sourceLKG)
        XCTAssertEqual(store.searchStatus(platform: "jd"), "on")
        store.requestFresh()
        XCTAssertEqual(harness.lastEtag, "tag")
        harness.confirm("another")
        XCTAssertEqual(harness.file.writes, 1)
        XCTAssertFalse(store.allowsTransactions)
        XCTAssertEqual(store.appliedFetchId, 0)
        store.requestFresh()
        harness.confirm(nil)
        XCTAssertEqual(harness.file.writes, 2)
        XCTAssertEqual(store.sourceRaw, ConfigStore.sourceLKG)
        XCTAssertEqual(store.appliedFetchId, 3)
        XCTAssertTrue(store.allowsTransactions)
        harness.now += 1500
        let relaunch = harness.makeStore()
        relaunch.onColdStart()
        harness.fail()
        XCTAssertEqual(relaunch.freshForMillis, 501)
    }

    func testNoOlderEtagWhenCurrentHasNone() {
        let harness = Harness()
        let store = harness.makeStore()
        store.onColdStart()
        harness.accept()
        store.requestFresh()
        harness.accept(etag: nil)
        harness.now += 2001
        store.requestFresh()
        XCTAssertNil(harness.lastEtag)
        harness.confirm()
        XCTAssertFalse(store.allowsTransactions)
        XCTAssertEqual(store.appliedFetchId, 2)
        XCTAssertEqual(harness.file.writes, 2)
    }

    func testAgeShapeAndFallback() {
        for bad in [nil, "0", "-7", "true", "1.2", "1.0", "2147483648", "null", #""2""#] {
            let harness = Harness()
            let store = harness.makeStore()
            store.onColdStart()
            harness.accept(bad)
            XCTAssertEqual(store.freshForMillis, 604_800_001, "age \(bad ?? "missing")")
            harness.now += 604_800_001
            XCTAssertFalse(store.allowsTransactions)
        }
    }

    func testUntrustedTimestampIsReadableOnly() {
        for saved in [nil, "0", "-1", "true", "3.2", "1000000001", "18446744073709551615"] {
            let harness = Harness()
            let age = saved.map { #""saved_at":\#($0),"# } ?? ""
            harness.file.value = """
            {"v":1,\(age)"data":{"features":{"search_status":{"jd":"on"}}}}
            """
            let store = harness.makeStore()
            store.onColdStart()
            XCTAssertFalse(store.allowsTransactions)
            XCTAssertEqual(store.searchStatus(platform: "jd"), "on")
        }
    }

    func testLate304CannotRepairClearedScope() throws {
        let harness = Harness()
        let store = harness.makeStore()
        store.onColdStart()
        harness.accept()
        store.onForeground()
        try store.clearForEnvironmentSwitch()
        harness.confirm()
        XCTAssertFalse(store.allowsTransactions)
        XCTAssertNil(harness.file.value)
        XCTAssertEqual(store.appliedFetchId, 0)
    }
}
