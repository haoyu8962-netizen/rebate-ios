import CouliNetwork
import Foundation
@testable import MeCore
import XCTest

private actor CopiesAPI: MeApi {
    var calls: [ApiCall] = []
    var owners: [RequestOwnership?] = []
    var answers: [ApiResult] = []

    func queue(_ answer: ApiResult) {
        answers.append(answer)
    }

    func send(
        _ call: ApiCall, isValid: @escaping @Sendable () -> Bool, sendAllowed: @escaping @Sendable () -> Bool,
        expected: RequestOwnership?
    ) async -> ApiResult {
        guard isValid(), sendAllowed(), !answers.isEmpty else { return .localReject(reason: "blocked") }
        calls.append(call)
        owners.append(expected)
        return answers.removeFirst()
    }
}

@MainActor
final class DataCopyTests: XCTestCase {
    private static let now: Int64 = 1_790_904_600_000
    private let endpoint = "https://files.example.test/ready.zip?ticket=sample%2Bcopy"
    private let identity = MeIdentity(level: MeLevel.member, account: "member-one",
                                      request: RequestOwnership(account: "member-one", generation: 2, epoch: 4),
                                      key: "member-one")
    private let api = CopiesAPI()
    private lazy var env = App13a2BranchMeEnv(identity: identity)
    private var visible = true
    private var returned: [URL] = []

    private func time(_ seconds: Int64) -> String {
        ISO8601DateFormatter().string(from: Date(timeIntervalSince1970: Double(Self.now / 1000 + seconds)))
    }

    private func row(_ id: String, _ status: String = "ready", ago: Int64 = 100, ttl: Int64 = 600) -> [String: Any] {
        ["copy_id": id, "generated_at": time(-ago), "expires_at": time(ttl), "status": status]
    }

    private func data(_ dict: [String: Any]) throws -> Data {
        try JSONSerialization.data(withJSONObject: dict)
    }

    private func success(_ dict: [String: Any]) throws -> ApiResult {
        try .success(data: data(dict), traceId: nil, idempotencyKey: nil)
    }

    private func prepared(_ transfer: DataCopyController.Transfer? = nil) -> DataCopyController {
        env.routes = [PersonalCopy.route]
        let deps = MeDeps(api: api, env: env, gates: MeGates(), local: nil, mask: nil, nickname: nil, notify: nil)
        return DataCopyController(deps: deps, identity: identity, page: UUID(), isVisible: { self.visible },
                                  transfer: transfer ?? { url in
                                      self.returned.append(url)
                                      return try self.file()
                                  })
    }

    private func file() throws -> CopyExportFile {
        try FileManager.default.createDirectory(at: CopyExportFile.folder, withIntermediateDirectories: true)
        let local = CopyExportFile.destination()
        try Data("sample".utf8).write(to: local)
        return try XCTUnwrap(CopyExportFile(local: local))
    }

    private func wait(_ check: () -> Bool) async {
        for _ in 0..<300 {
            if check() {
                return
            }
            try? await Task.sleep(for: .milliseconds(10))
        }
        XCTFail("副本操作未结束")
    }

    private func load(_ controller: DataCopyController) async throws -> PersonalCopy {
        await api.queue(try success(["items": [row("ready")]]))
        controller.load()
        controller.load()
        await wait { controller.phase == .loaded }
        return try XCTUnwrap(controller.rows.first)
    }

    func testOnlyAvailableAppCopiesAreSortedDeduplicatedAndUnexpired() throws {
        var outside = row("chat")
        outside["delivery"] = "wecom_session"
        let items = [row("a"), row("b", "delivered", ago: 50), row("a"), row("c", ttl: 0),
                     row("d", "cancelled"), row("e", "failed"), row("../other"), row("no", "pending"), outside]
        let list = try XCTUnwrap(PersonalCopy.available(data(["items": items]), now: Self.now))
        XCTAssertEqual(list.map(\.id), ["b", "a"])
        XCTAssertNil(PersonalCopy.available(nil, now: Self.now))
        XCTAssertEqual(try PersonalCopy.available(data(["items": []]), now: Self.now), [])
        XCTAssertNil(CopyExportFile(local: try XCTUnwrap(URL(string: endpoint))))
    }

    func testLinkMustBeShortLivedSignedAndSecure() throws {
        let copy = try XCTUnwrap(PersonalCopy.available(data(["items": [row("a")]]), now: Self.now)?.first)
        let valid = try data(["url": endpoint, "url_expires_at": time(300)])
        XCTAssertEqual(copy.signedLocation(valid, now: Self.now)?.absoluteString, endpoint)
        for url in ["https://files.example.test/a.zip", "file:///a.zip?key=1", "http://files.example.test/f?x=1",
                    "https://x@files.example.test/file?x=1", endpoint + "#other", "https://127.0.0.1/file?x=1"] {
            let invalid = try data(["url": url, "url_expires_at": time(30)])
            XCTAssertNil(copy.signedLocation(invalid, now: Self.now))
        }
        for ttl: Int64 in [0, -1, 301] {
            let invalid = try data(["url": endpoint, "url_expires_at": time(ttl)])
            XCTAssertNil(copy.signedLocation(invalid, now: Self.now))
        }
        let expiring = try XCTUnwrap(PersonalCopy.available(data(["items": [row("b", ttl: 10)]]), now: Self.now)?.first)
        XCTAssertNil(expiring.signedLocation(valid, now: Self.now))
    }

    func testOnlyATapSignsOnceAndDismissalErasesOnlyTheLocalExport() async throws {
        env.scope = "deletion_only"
        let controller = prepared()
        let item = try await load(controller)
        let first = await api.calls
        XCTAssertEqual(first.map(\.operationId), [PersonalCopy.list])
        XCTAssertTrue(returned.isEmpty)
        await api.queue(try success(["url": endpoint, "url_expires_at": time(200)]))
        controller.download(item)
        controller.download(item)
        await wait { controller.document != nil }
        let file = try XCTUnwrap(controller.document)
        let calls = await api.calls
        XCTAssertEqual(calls.map(\.operationId), [PersonalCopy.list, PersonalCopy.download])
        XCTAssertEqual(calls.last?.pathParams, ["id": "ready"])
        let owners = await api.owners
        XCTAssertEqual(owners, [identity.request, identity.request])
        XCTAssertEqual(returned.map(\.absoluteString), [endpoint])
        controller.dismiss(UUID())
        XCTAssertTrue(FileManager.default.fileExists(atPath: file.local.path))
        controller.dismiss(file.id)
        XCTAssertFalse(FileManager.default.fileExists(atPath: file.local.path))
        XCTAssertNil(controller.document)
        await api.queue(try success(["url": endpoint, "url_expires_at": time(100)]))
        controller.download(item)
        await wait { controller.document != nil }
        let next = try XCTUnwrap(controller.document)
        XCTAssertNotEqual(file.id, next.id)
        XCTAssertEqual(returned.count, 2)
        controller.leave()
        XCTAssertFalse(FileManager.default.fileExists(atPath: next.local.path))
        XCTAssertTrue(controller.rows.isEmpty)
    }

    func testExpiredDoesNotIssueARequestAndAnotherAccountCannotDownload() async throws {
        let controller = prepared()
        let item = try await load(controller)
        env.current = false
        controller.download(item)
        env.current = true
        visible = false
        controller.download(item)
        visible = true
        env.displayClock = item.expiresAt
        controller.download(item)
        XCTAssertTrue(controller.rows.isEmpty)
        let calls = await api.calls
        XCTAssertEqual(calls.count, 1)
        XCTAssertEqual(controller.message, "data_copy.unavailable")
    }

    func testNotFoundDoesNotRevealWhetherSomeoneElseOwnsTheCopy() async throws {
        let controller = prepared()
        let item = try await load(controller)
        await api.queue(.failure(code: 30701, msg: "server detail", data: nil, traceId: nil,
                                 effect: ErrorEffect(code: 30701, kind: .toast), idempotencyKey: nil))
        controller.download(item)
        await wait { controller.busy == nil }
        XCTAssertEqual(controller.message, "data_copy.unavailable")
        XCTAssertTrue(controller.rows.isEmpty)
        XCTAssertTrue(returned.isEmpty)
    }

    func testRateLimitBlocksNewListAndDownload() async throws {
        let controller = prepared()
        let item = try await load(controller)
        var effect = ErrorEffect(code: 42901, kind: .disableButton)
        effect.disableMillis = 60_000
        await api.queue(.failure(code: 42901, msg: "", data: nil, traceId: nil, effect: effect, idempotencyKey: nil))
        controller.download(item)
        await wait { controller.busy == nil }
        XCTAssertTrue(controller.gate.active)
        controller.download(item)
        controller.load()
        let calls = await api.calls
        XCTAssertEqual(calls.count, 2)
        controller.gate.reset()
    }

    func testCopyExpiresWhileBeingDownloaded() async throws {
        let late = try file()
        let controller = prepared { _ in
            self.env.displayClock += 601_000
            return late
        }
        let item = try await load(controller)
        await api.queue(try success(["url": endpoint, "url_expires_at": time(100)]))
        controller.download(item)
        await wait { controller.busy == nil }
        XCTAssertNil(controller.document)
        XCTAssertFalse(FileManager.default.fileExists(atPath: late.local.path))
        XCTAssertEqual(controller.message, "data_copy.unavailable")
        XCTAssertTrue(controller.rows.isEmpty)
    }

    func testLeavingDuringTransferDiscardsEvenAnUncooperativeLateFile() async throws {
        let late = try file()
        var finish: CheckedContinuation<CopyExportFile, Never>?
        let controller = prepared { _ in await withCheckedContinuation { finish = $0 } }
        let item = try await load(controller)
        await api.queue(try success(["url": endpoint, "url_expires_at": time(100)]))
        controller.download(item)
        await wait { finish != nil }
        controller.leave()
        finish?.resume(returning: late)
        await wait { !FileManager.default.fileExists(atPath: late.local.path) }
        XCTAssertNil(controller.document)
        XCTAssertTrue(controller.rows.isEmpty)
    }
}
