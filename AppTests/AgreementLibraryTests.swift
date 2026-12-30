import ClientCore
@testable import Couli
import CouliNetwork
import CryptoKit
import Foundation
import Login
import Privacy
import XCTest

enum PublishedFixture {
    static let text = #"{"type":"doc","content":[{"type":"paragraph","content":[{"type":"text","text":"已核对的测试正文"}]}]}"#

    static func publication(_ type: String = "privacy", version: Int,
                            body: String = text) throws -> AgreementPublication {
        let digest = SHA256.hash(data: Data(body.utf8)).map { String(format: "%02x", $0) }.joined()
        let metadata: [String: Any] = [
            "type": type, "version": version, "article_id": type + "-page", "article_version": 7, "text_sha256": digest,
        ]
        let data = try JSONSerialization.data(withJSONObject: ["metadata": metadata, "body": body])
        return try JSONDecoder().decode(AgreementPublication.self, from: data)
    }

    static func bundle() throws -> BundledAgreements {
        let documents = try AgreementPublication.types.sorted().map { type in
            let record = try publication(type, version: 1)
            return BundledAgreement(
                type: type, version: 1, title: type, blocks: try AgreementText.render(record.body),
                textSHA256: record.metadata.textSHA256, articleID: record.metadata.articleID, articleVersion: 7
            )
        }
        return BundledAgreements(format: 1, status: .published, draftEdition: nil, documents: documents)
    }

    @MainActor static func library(
        in directory: URL, environment: String = "prod", current: @escaping () -> String = { "prod" },
        fetch: @escaping AgreementLibrary.Fetch = { try? publication($0, version: 2) }
    ) throws -> AgreementLibrary {
        try XCTUnwrap(AgreementLibrary(
            bundle: bundle(), environment: environment, currentEnvironment: current,
            file: ClientFile(name: "verified.json", baseDirectory: directory), fetch: fetch
        ))
    }
}

@MainActor
final class AgreementLibraryTests: XCTestCase {
    private var directory: URL {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        addTeardownBlock { try? FileManager.default.removeItem(at: directory) }
        return directory
    }

    func testRenderingKeepsHeadingsListsTargetsAndUnicode() throws {
        let source = #"""
        {"type":"doc","content":[{"type":"heading","content":[{"type":"text","text":"第六章"}]},
        {"type":"orderedList","attrs":{"start":5},"content":[{"type":"listItem","content":[
        {"type":"paragraph","content":[{"type":"text","text":"咨询","marks":[{"type":"bold"}]},{"type":"hardBreak"},
        {"type":"text","text":"邮箱","marks":[{"type":"link","attrs":{"href":"mailto:mail@example.org"}}]}]}]}]}]}
        """#
        let blocks = try AgreementText.render(source)
        XCTAssertEqual(blocks.map(\.text), ["第六章", "5. 咨询\n邮箱（mailto:mail@example.org）"])
        XCTAssertEqual(blocks.map(\.style), [.heading, .item])
    }

    func testUnsupportedOrIncompleteBodyNeverBecomesAnAgreement() throws {
        for invalid in [
            "{}", #"{"type":"doc"}"#, #"{"type":"doc","content":[{"type":"heading"}]}"#,
            #"{"type":"doc","content":[{"type":"image"}]}"#,
            #"{"type":"doc","content":[{"type":"paragraph","content":[{"type":"text","text":"a","marks":[{}]}]}]}"#,
        ] {
            XCTAssertThrowsError(try AgreementText.render(invalid))
        }
        let type = "privacy"
        let base = try XCTUnwrap(PublishedFixture.bundle().document(type: type))
        let changed = try PublishedFixture.publication(version: 1, body: PublishedFixture.text + " ")
        XCTAssertNil(AgreementText.document(changed, replacing: base))
        let wrong = try PublishedFixture.publication("agreement", version: 3)
        XCTAssertNil(AgreementText.document(wrong, replacing: base))
    }

    func testCacheIsBoundToEnvironmentAndRecheckedOnEveryColdStart() async throws {
        let root = directory
        let book = try PublishedFixture.library(in: root)
        let refreshed = await book.refresh(type: "privacy")
        XCTAssertTrue(refreshed)
        XCTAssertEqual(try PublishedFixture.library(in: root).versions?.privacy, 2)
        let other = try PublishedFixture.library(in: root, environment: "other", current: { "other" })
        XCTAssertEqual(other.versions?.privacy, 1)
        let file = ClientFile(name: "verified.json", baseDirectory: root)
        let original = try XCTUnwrap(file.read())
        try file.write(original.replacingOccurrences(of: "测试正文", with: "另一份正文"))
        XCTAssertEqual(try PublishedFixture.library(in: root).versions?.privacy, 1)
        try file.write("{")
        XCTAssertEqual(try PublishedFixture.library(in: root).versions?.privacy, 1)
    }

    func testReadingOnLaunchAndLoginPinsAllVersionsUntilClosing() async throws {
        for flow in [AgreementLibrary.Reading.launch, .login] {
            let book = try PublishedFixture.library(in: directory)
            book.pin(for: flow)
            for type in ["privacy", "agreement"] {
                let success = await book.refresh(type: type)
                XCTAssertTrue(success)
                XCTAssertEqual(book.document(type: type)?.version, 1)
            }
            XCTAssertEqual(book.versions, LegalVersions(privacy: 1, agreement: 1))
            book.unpin(flow)
            XCTAssertEqual(book.versions, LegalVersions(privacy: 2, agreement: 2))
        }
    }

    func testOrdinaryUpdateWaitsUntilColdStartThenConsentRecordsExactReadVersion() async throws {
        let root = directory
        let book = try PublishedFixture.library(in: root)
        let store = MemoryPrivacyStore()
        let initial = PrivacyController(store: store, agreements: book)
        initial.agree()
        XCTAssertEqual(store.consentedVersion, "1")
        XCTAssertEqual(store.consentedAgreementVersion, "1")
        _ = await book.refresh(type: "agreement")
        XCTAssertFalse(initial.state.mustPrompt)
        let next = try PublishedFixture.library(in: root)
        let restarted = PrivacyController(store: store, agreements: next)
        XCTAssertTrue(restarted.state.mustPrompt)
        next.pin(for: .launch)
        _ = await next.refresh(type: "privacy")
        restarted.agree()
        XCTAssertEqual(store.consentedVersion, "1")
        XCTAssertEqual(store.consentedAgreementVersion, "2")
        let updated = PrivacyController(store: store, agreements: try PublishedFixture.library(in: root))
        XCTAssertTrue(updated.isPrompting)
        updated.agree()
        XCTAssertEqual(store.consentedVersion, "2")
        XCTAssertEqual(updated.pendingFirstConsent?.version, 2)
    }

    func testOnlyRemoteConfigCanSelectANewerVersionAndLocalApprovalStaysUntouched() async throws {
        var pending: [(ConfigReply) -> Void] = []
        let hint = #"{"legal":{"privacy":{"version":2},"agreement":{"version":1}}}"#
        let config = ConfigStore(
            readFile: { nil }, writeFile: { _ in }, fetcher: { _, done in pending.append(done) },
            clock: { 1 }, bundled: hint
        )
        let book = try PublishedFixture.library(in: directory)
        let store = MemoryPrivacyStore()
        let privacy = PrivacyController(store: store, agreements: book)
        privacy.agree()
        book.observe(config)
        config.onColdStart()
        await settle(2)
        XCTAssertEqual(book.versions?.privacy, 1)
        try XCTUnwrap(pending.first)(ConfigReply(kindRaw: ConfigReply.ok, bodyJson: hint, etag: nil))
        await waitUntil { book.versions?.privacy == 2 }
        XCTAssertFalse(privacy.isPrompting)
        XCTAssertEqual(store.consentedVersion, "1")
        XCTAssertEqual(book.versions?.agreement, 1)
        XCTAssertEqual(privacy.pendingFirstConsent?.version, 1)
    }

    func testConfigDemandingAThirdVersionCannotBeSatisfiedBySecondVersion() async throws {
        var pending: [(ConfigReply) -> Void] = []
        let config = ConfigStore(
            readFile: { nil }, writeFile: { _ in }, fetcher: { _, done in pending.append(done) },
            clock: { 1 }, bundled: "{}"
        )
        let book = try PublishedFixture.library(in: directory)
        book.observe(config)
        config.onColdStart()
        try XCTUnwrap(pending.first)(ConfigReply(
            kindRaw: ConfigReply.ok, bodyJson: #"{"legal":{"privacy":{"version":3}}}"#, etag: nil
        ))
        let result = await book.prepareRenewal()
        XCTAssertFalse(result)
        XCTAssertEqual(book.versions?.privacy, 1)
    }

    func testRenewalRequiresOnlineConfirmationEvenWithAValidCache() async throws {
        let root = directory
        let library = try PublishedFixture.library(in: root)
        _ = await library.refresh(type: "privacy")
        let offline = try PublishedFixture.library(in: root, fetch: { _ in nil })
        let ready = await offline.prepareRenewal()
        XCTAssertFalse(ready)
        XCTAssertEqual(offline.versions?.privacy, 2)
        let older = try PublishedFixture.library(in: root, fetch: { try? PublishedFixture.publication($0, version: 1) })
        let rolledBack = await older.prepareRenewal()
        XCTAssertFalse(rolledBack)
        XCTAssertEqual(older.versions?.privacy, 2)
    }
}
