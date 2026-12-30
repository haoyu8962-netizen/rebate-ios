@testable import BridgeHost
import Foundation
import XCTest

extension RecordingServices: BridgeImages {
    func closeImagePreview() {
        calls.append("closePreview")
    }

    func previewImages(_ urls: [String], at index: Int) -> BridgeOutcome {
        calls.append("preview-\(index)-\(urls.count)")
        return .ok()
    }

    func saveImages(_ urls: [String], isCurrent: @escaping @MainActor () -> Bool) async -> BridgeOutcome {
        lastValidity = isCurrent
        calls.append("request")
        await imageGate?.wait()
        guard isCurrent() else { return .fail(BridgeCode.nativeError) }
        calls.append("write-\(urls.count)")
        return .ok(["succeeded": urls.count])
    }
}

@MainActor
final class BridgeImageTests: XCTestCase {
    private let origin = "https://h5.example.test"
    private let url = "https://h5.example.test/image.png"
    private let services = RecordingServices()
    private let ui = RecordingUI()
    private var disabled = Set<String>()
    private let save = "media.saveImage"
    private let preview = "media.previewImage"
    private var account: String? = "u1#1"
    private var update = BridgeUpdateState.supported

    private lazy var host = BridgeHost(
        protocol: { [origin] in BridgeProtocol(trustedOrigins: [origin], linkPatterns: [:], shareDomains: []) },
        caller: { [unowned self] in
            BridgeCallerState(privacy: BridgePrivacy.consented, accountKey: account, update: update)
        },
        services: services, ui: ui, awaitUpdate: { BridgeUpdateState.supported },
        disabledMethods: { [unowned self] in disabled }
    )

    private func run(
        _ method: String, urls: [String]? = nil, index: Int? = nil,
        gesture: Bool = true, trusted: Bool = true, main: Bool = true
    ) -> Reply {
        var params: [String: Any] = ["urls": urls ?? [url]]
        params["index"] = index
        let raw = JSONKind.encode(["v": 1, "id": UUID().uuidString, "method": method, "params": params]) ?? ""
        let reply = Reply()
        host.handle(raw: raw, origin: trusted ? origin : "https://untrusted.invalid", isMainFrame: main,
                    userGesture: gesture) { reply.values.append($0) }
        return reply
    }

    func testPermissionRequiresTrustedTopLevelTapAndLogin() {
        XCTAssertEqual(run(save, trusted: false).code, 90403)
        XCTAssertEqual(run(save, main: false).code, 90403)
        XCTAssertEqual(run(save, gesture: false).code, 90404)
        XCTAssertEqual(run(save, urls: []).code, 90002)
        XCTAssertEqual(run(save, urls: Array(repeating: url, count: 10)).code, 90002)
        XCTAssertEqual(run(save, urls: ["http://media.invalid/"]).code, 90002)
        disabled.insert(save)
        XCTAssertEqual(run(save).code, 90403)
        disabled.removeAll()
        account = nil
        XCTAssertEqual(run(save).code, 90401)
        XCTAssertTrue(services.calls.isEmpty)
    }

    func testReadonlyPreviewValidatesPositionAndClosesWithDocument() async {
        account = nil
        update = BridgeUpdateState.unknown
        let first = run(preview, gesture: false)
        let last = run(preview, urls: [url, url], index: 1)
        let beyond = run(preview, index: 1)
        await waitFor("预览均结算") { [first, last, beyond].allSatisfy { $0.code != nil } }
        XCTAssertEqual(first.code, 0)
        XCTAssertEqual(last.code, 0)
        XCTAssertEqual(beyond.code, 90002)
        XCTAssertEqual(services.calls.sorted(), ["preview-0-1", "preview-1-2"])
        host.invalidate()
        XCTAssertEqual(services.calls.last, "closePreview")
    }

    func testSaveValidatesImmediatelyBeforeWrite() async {
        let result = run(save, urls: [url, url])
        await waitFor("相册保存返回") { result.code != nil }
        XCTAssertEqual(result.code, 0)
        XCTAssertEqual(services.calls, ["request", "write-2"])
        XCTAssertEqual(result.values.count, 1)
        XCTAssertEqual(services.lastValidity?(), false)
    }

    func testSwitchingAccountOrDisablingMethodDuringPermissionNeverWrites() async {
        for change in ["account", "update", "remote", "navigation"] {
            services.calls = []
            services.imageGate = Gate()
            let result = run(save)
            await waitFor("等待权限") { self.services.calls == ["request"] }
            switch change {
            case "account": account = "u1#2"
            case "update": update = BridgeUpdateState.below
            case "remote": disabled.insert(save)
            default: host.invalidate()
            }
            XCTAssertEqual(services.lastValidity?(), false)
            services.imageGate?.open()
            await waitFor("权限回来后结算") { result.code != nil }
            XCTAssertEqual(result.code, 90500)
            XCTAssertFalse(services.calls.contains("write-1"))
            XCTAssertEqual(result.values.count, 1)
            update = BridgeUpdateState.supported
            disabled.removeAll()
        }
    }
}
