import ClientCore
import Config
@testable import Couli
import Foundation
import Generated
import ProductSearch
import Router
import XCTest

@MainActor
final class SearchHistoryStorageTests: XCTestCase {
    private typealias Scope = SearchHistoryStorage.Scope
    private var current: Scope? = Scope(environment: "prod", epoch: "login-A")
    private let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)

    private var file: ClientFile {
        ClientFile(name: "search-fixture.json", baseDirectory: folder)
    }

    override func tearDown() async throws {
        if FileManager.default.fileExists(atPath: folder.path) {
            try FileManager.default.removeItem(at: folder)
        }
    }

    private func pair() -> (SearchHistory, SearchHistoryStorage) {
        let storage = SearchHistoryStorage(file: file)
        let history = SearchHistory()
        storage.bind(history: history, scope: { [weak self] in self?.current })
        history.onOpen?()
        return (history, storage)
    }

    func testOldRecordsAndNewWritesExcludeExternalMaterial() throws {
        let raw = """
        {"scope":{"environment":"prod","epoch":"login-A"},
        "words":["tea","https://e.tb.cn/item","￥a12345678￥","邀请码 ABCDEF"]}
        """
        try file.write(raw)
        let (history, storage) = pair()
        XCTAssertEqual(history.keywords, ["tea"])
        let clean = try XCTUnwrap(file.read())
        XCTAssertTrue(clean.contains("tea"))
        XCTAssertFalse(clean.contains("tb.cn"))
        XCTAssertFalse(clean.contains("邀请码"))
        history.record("https://item.jd.com/example")
        XCTAssertFalse(try XCTUnwrap(file.read()).contains("jd.com"))
        withExtendedLifetime(storage) {}
    }

    func testColdLaunchAndManualClearNeverRestoresRemovedWords() throws {
        let (history, storage) = pair()
        for index in 1...25 {
            history.record("tea \(index)")
        }
        XCTAssertTrue(FileManager.default.fileExists(atPath: file.url.path))
        let saved = try file.url.resourceValues(forKeys: [.isExcludedFromBackupKey])
        XCTAssertEqual(saved.isExcludedFromBackup, true)
        let (again, second) = pair()
        XCTAssertEqual(again.keywords, history.keywords)
        XCTAssertEqual(again.keywords.count, 20)
        again.clear()
        XCTAssertNil(try file.read())
        XCTAssertTrue(pair().0.keywords.isEmpty)
        withExtendedLifetime((storage, second)) {}
    }

    func testOwnerChangeOrMissingPermissionCannotReadPreviousHistory() throws {
        let (history, storage) = pair()
        history.record("private")
        current = nil
        XCTAssertEqual(pair().0.keywords, [])
        current = Scope(environment: "prod", epoch: "login-B")
        storage.sessionChanged()
        XCTAssertTrue(history.keywords.isEmpty)
        XCTAssertNil(try file.read())
        history.record("b")
        current = Scope(environment: "test", epoch: "login-B")
        XCTAssertTrue(pair().0.keywords.isEmpty)
        XCTAssertNil(try file.read())
    }

    func testBothCleanupRegistriesRemoveMemoryAndFile() throws {
        let (history, storage) = pair()
        let privacy = EnvironmentSwitchCleanerRegistry()
        let environment = EnvironmentSwitchCleanerRegistry()
        storage.register(withdrawal: privacy, environmentSwitch: environment)
        storage.register(withdrawal: privacy, environmentSwitch: environment)
        XCTAssertEqual(privacy.registeredNames, [storage.cleanerName])
        XCTAssertEqual(environment.registeredNames, [storage.cleanerName])
        history.record("tea")
        XCTAssertTrue(privacy.cleanAll().isEmpty)
        XCTAssertTrue(history.keywords.isEmpty)
        XCTAssertNil(try file.read())
        history.onOpen?()
        history.record("coffee")
        XCTAssertNotNil(try file.read())
        XCTAssertTrue(environment.cleanAll().isEmpty)
        XCTAssertTrue(history.keywords.isEmpty)
        XCTAssertNil(try file.read())
    }

    func testTargetRejectsUnknownInvalidAndExternalButAllowsSignedH5() {
        func request(_ name: String, _ params: [String: Any]) -> RouteRequest? {
            ConfiguredTarget.request(["route": name, "params": params], routes: Routes.all,
                                     version: "1.0.0", targets: .init(bridgeOrigins: ["https://h5.example.test"]))
        }
        XCTAssertNotNil(request("Search", ["q": "milk", "platform": "taobao"]))
        XCTAssertNotNil(request("WebPage", ["url": "https://h5.example.test/info"]))
        XCTAssertNil(request("WebPage", ["url": "https://unknown.example.test/info"]))
        XCTAssertNil(request("ExternalPage", ["url": "https://unknown.example.test/info"]))
        XCTAssertNil(request("Search", ["platform": "other"]))
        XCTAssertNil(request("ProductDetail", [:]))
        XCTAssertNil(request("DoesNotExist", [:]))
        XCTAssertNil(request("Favorites", [:]))
    }
}
