#if DEBUG
import ClientCore
import CouliNetwork
import CryptoKit
import Foundation
import Privacy

/// XCUITest 专用，仍走正式客户端的元数据查询、正文校验、弹窗和重放。与真实的协议文件和同意记录隔离。
final class DebugPrivacyRenewal: @unchecked Sendable {
    static let shared = DebugPrivacyRenewal()
    private static let enabled = ["-CouliFakeLoginServer", "-CouliFakeTradeLoggedIn", "-CouliRenewalFixture"]
        .allSatisfy(ProcessInfo.processInfo.arguments.contains)
    private static let body = #"""
    {"type":"doc","content":[
      {"type":"heading","content":[{"type":"text","text":"隐私政策更新说明"}]},
      {"type":"paragraph","content":[{"type":"text","text":"此页仅用于测试协议更新和阅读流程。"}]},
      {"type":"heading","content":[{"type":"text","text":"本次选择"}]},
      {"type":"paragraph","content":[{"type":"text","text":"你可以继续查看协议并决定是否同意。不同意时，可以使用基本模式。"}]}
    ]}
    """#
    private static let hash = SHA256.hash(data: Data(body.utf8)).map { String(format: "%02x", $0) }.joined()
    private let lock = NSLock()
    private var accepted = false

    @MainActor
    static func controller(_ network: AppNetwork) -> PrivacyController? {
        guard enabled, let bundle = BundledAgreements.current else { return nil }
        let sources = bundle.documents.map {
            BundledAgreement(
                type: $0.type, version: 1, title: $0.title,
                blocks: [.init(role: nil, style: .paragraph, text: "仅用于协议更新流程测试。")],
                textSHA256: String(repeating: "0", count: 64), articleID: $0.type, articleVersion: 1
            )
        }
        let base = BundledAgreements(format: 1, status: .published, draftEdition: nil, documents: sources)
        let file = ClientFile(name: "renewal-ui.json", baseDirectory: FileManager.default.temporaryDirectory)
        try? file.write(nil)
        let client = network.client
        guard let library = AgreementLibrary(
            bundle: base, environment: "fixture", currentEnvironment: { "fixture" },
            file: file, fetch: { await client.currentAgreement(type: $0) }
        ) else { return nil }
        let store = MemoryPrivacyStore()
        store.commitConsent(version: "1", agreement: "1", atMillis: 1, pending: false)
        return PrivacyController(
            store: store, agreements: library,
            deviceRegistration: { done in network.registerDevice(done: done) }
        )
    }

    func answer(_ method: String, _ path: String, _ body: [String: Any]) -> (Int, String)? {
        guard Self.enabled else { return nil }
        let fromSheet = ProcessInfo.processInfo.arguments.contains("-CouliRenewalFromSheet")
        switch (method, path) {
        case ("GET", "/v1/me") where !fromSheet, ("POST", "/v1/auth/step-up") where fromSheet:
            return lock.withLock { accepted } ? nil : (10004, #"{"consent_type":"privacy"}"#)
        case ("GET", "/v1/agreements/privacy"):
            return (0, Self.text([
                "type": "privacy", "version": 2, "article_id": "privacy-read", "article_version": 3,
                "text_sha256": Self.hash,
            ]))
        case ("GET", "/v1/articles/privacy-read"):
            return (0, Self.text([
                "article_id": "privacy-read", "category": "agreement", "version": 3, "body": Self.body,
            ]))
        case ("POST", "/v1/consents") where body["type"] as? String == "privacy":
            guard body["version"] as? Int == 2, body["accepted"] as? Bool == true else { return (20001, "null") }
            lock.withLock { accepted = true }
            return (0, "{}")
        default:
            return nil
        }
    }

    private static func text(_ data: [String: Any]) -> String {
        guard let bytes = try? JSONSerialization.data(withJSONObject: data) else { return "null" }
        return String(data: bytes, encoding: .utf8) ?? "null"
    }
}
#endif
