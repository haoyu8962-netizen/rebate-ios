import CouliNetwork
import Foundation
@testable import MeCore
import Session
import XCTest

/// 本地接口替身：两个方法共用同一队列，只有带时间的方法会交出本次响应的 HTTP Date（毫秒，整秒）。
private actor DatedCopiesAPI: MeApi {
    private(set) var operations: [String] = []
    private var answers: [(ApiResult, Int64?)] = []

    func queue(_ answer: ApiResult, date: Int64?) {
        answers.append((answer, date))
    }

    func send(
        _ call: ApiCall, isValid: @escaping @Sendable () -> Bool, sendAllowed: @escaping @Sendable () -> Bool,
        expected _: RequestOwnership?
    ) async -> ApiResult {
        take(call, allowed: isValid() && sendAllowed()).0
    }

    func sendWithResponseDate(
        _ call: ApiCall, isValid: @escaping @Sendable () -> Bool, sendAllowed: @escaping @Sendable () -> Bool,
        expected _: RequestOwnership?
    ) async -> (ApiResult, Int64?) {
        take(call, allowed: isValid() && sendAllowed())
    }

    private func take(_ call: ApiCall, allowed: Bool) -> (ApiResult, Int64?) {
        guard allowed, !answers.isEmpty else { return (.localReject(reason: "blocked"), nil) }
        operations.append(call.operationId)
        return answers.removeFirst()
    }
}

/// 副本下载链接的有效期按本次响应的 Date 判断；没有 Date 时仍按本机显示时钟执行严格的五分钟边界。
@MainActor
final class CopyResponseClockTests: XCTestCase {
    private let endpoint = "https://files.example.test/ready.zip?ticket=sample%2Bcopy"
    private let identity = MeIdentity(level: MeLevel.member, account: "member-one",
                                      request: RequestOwnership(account: "member-one", generation: 2, epoch: 4),
                                      key: "member-one")
    private lazy var env = App13a2BranchMeEnv(identity: identity)
    /// 服务端此刻：取环境替身的固定时钟并对齐到整秒，不读真实时间。
    private lazy var serverNow: Int64 = env.nowMillis() / 1000 * 1000
    private var received: [URL] = []

    /// 相对服务端此刻的秒数 → 契约时间文本。
    private func time(_ seconds: Int64) -> String {
        ISO8601DateFormatter().string(from: Date(timeIntervalSince1970: Double(serverNow / 1000 + seconds)))
    }

    private func success(_ body: [String: Any]) throws -> ApiResult {
        let data = try JSONSerialization.data(withJSONObject: body)
        return .success(data: data, traceId: nil, idempotencyKey: nil)
    }

    private func settle(_ check: () -> Bool) async {
        for _ in 0..<300 {
            if check() {
                return
            }
            try? await Task.sleep(for: .milliseconds(10))
        }
        XCTFail("副本操作未结束")
    }

    private func makeController(_ api: DatedCopiesAPI) -> DataCopyController {
        let fixed = serverNow
        let deps = MeDeps(api: api, env: env, gates: MeGates(clock: { fixed }), local: nil, mask: nil,
                          nickname: nil, notify: nil)
        return DataCopyController(deps: deps, identity: identity, page: UUID(), isVisible: { true },
                                  transfer: { url in
                                      // 只记录交给系统下载的链接，不写文件、不联网。
                                      self.received.append(url)
                                      throw CocoaError(.userCancelled)
                                  })
    }

    /// 走完一次「列表 → 用户点击 → 签名响应」，返回真正交给下载的链接。`deadline`、`copyExpires` 都是相对服务端此刻的秒数。
    private func tap(
        slowBy: Int64, dated: Bool = true, deadline: Int64, copyExpires: Int64 = 600
    ) async throws -> [String] {
        let api = DatedCopiesAPI()
        env.routes = [PersonalCopy.route]
        env.displayClock = serverNow - slowBy * 1000
        received = []
        let controller = makeController(api)

        let list = try success(["items": [[
            "copy_id": "ready", "generated_at": time(-600), "expires_at": time(copyExpires), "status": "ready",
        ]]])
        await api.queue(list, date: serverNow)
        controller.load()
        await settle { controller.phase == .loaded }
        let item = try XCTUnwrap(controller.rows.first)
        XCTAssertTrue(received.isEmpty, "用户点击前不能下载")

        let link = try success(["url": endpoint, "url_expires_at": time(deadline)])
        await api.queue(link, date: dated ? serverNow : nil)
        controller.download(item)
        XCTAssertEqual(controller.busy, item.id, "点击后应进入处理中")
        await settle { controller.busy == nil }

        let operations = await api.operations
        XCTAssertEqual(operations, [PersonalCopy.list, PersonalCopy.download])
        XCTAssertNil(controller.document)
        return received.map(\.absoluteString)
    }

    func testSlowDeviceAcceptsFiveMinuteLinkMeasuredFromResponseDate() async throws {
        for slow: Int64 in [0, 10, 299] {
            let urls = try await tap(slowBy: slow, deadline: 300)
            XCTAssertEqual(urls, [endpoint], "本机慢 \(slow) 秒时，Date 后 300 秒过期的链接应有效")
        }
    }

    func testSlowDeviceRejectsLinkAlreadyExpiredAtResponseDate() async throws {
        for slow: Int64 in [10, 299] {
            for deadline: Int64 in [0, -1] {
                let urls = try await tap(slowBy: slow, deadline: deadline)
                XCTAssertEqual(urls, [], "本机慢 \(slow) 秒时，Date 后 \(deadline) 秒过期的链接应拒绝")
            }
            let alive = try await tap(slowBy: slow, deadline: 1)
            XCTAssertEqual(alive, [endpoint], "本机慢 \(slow) 秒时，按 Date 还剩 1 秒的链接应有效")
        }
    }

    func testSlowDeviceRejectsLinkLongerThanFiveMinutesFromResponseDate() async throws {
        for slow: Int64 in [0, 10, 299] {
            let urls = try await tap(slowBy: slow, deadline: 301)
            XCTAssertEqual(urls, [], "本机慢 \(slow) 秒时，Date 后 301 秒过期的链接应拒绝")
        }
    }

    func testLinkCannotOutliveCopyEvenWithResponseDate() async throws {
        for slow: Int64 in [10, 299] {
            let within = try await tap(slowBy: slow, deadline: 200, copyExpires: 200)
            XCTAssertEqual(within, [endpoint], "本机慢 \(slow) 秒时，与副本同时到期的链接应有效")
            let beyond = try await tap(slowBy: slow, deadline: 201, copyExpires: 200)
            XCTAssertEqual(beyond, [], "本机慢 \(slow) 秒时，晚于副本有效期的链接应拒绝")
        }
    }

    func testMissingResponseDateKeepsStrictDeviceClockBoundary() async throws {
        for slow: Int64 in [0, 10, 299] {
            let longest = try await tap(slowBy: slow, dated: false, deadline: 300 - slow)
            XCTAssertEqual(longest, [endpoint], "缺 Date、本机慢 \(slow) 秒：本机时钟后 300 秒应有效")
            let tooLong = try await tap(slowBy: slow, dated: false, deadline: 301 - slow)
            XCTAssertEqual(tooLong, [], "缺 Date、本机慢 \(slow) 秒：本机时钟后 301 秒应拒绝")
            let expired = try await tap(slowBy: slow, dated: false, deadline: -slow)
            XCTAssertEqual(expired, [], "缺 Date、本机慢 \(slow) 秒：本机时钟已到期应拒绝")
        }
    }

    func testMissingResponseDateDoesNotBorrowTheListResponseDate() async throws {
        for slow: Int64 in [10, 299] {
            let urls = try await tap(slowBy: slow, dated: false, deadline: 300)
            XCTAssertEqual(urls, [], "缺 Date、本机慢 \(slow) 秒：不能用别的响应时间放宽五分钟边界")
        }
    }
}

extension DatedCopiesAPI: CopyDateAPI {}

/// 真实 ApiClient 的本地应答：由 URLProtocol 直接给出固定的 HTTP Date，不连任何地址。
private final class CopyDateReplyProtocol: URLProtocol {
    static let dateText = "Sun, 06 Nov 1994 08:49:37 GMT"
    static let dateMillis: Int64 = 784_111_777_000

    override static func canInit(with _: URLRequest) -> Bool {
        true
    }

    override static func canonicalRequest(for request: URLRequest) -> URLRequest {
        request
    }

    override func startLoading() {
        let url = request.url ?? URL(fileURLWithPath: "/")
        let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: "HTTP/1.1",
                                       headerFields: ["Date": Self.dateText])
        let body = #"{"code":0,"msg":"","data":{},"trace_id":"trace-copy-date"}"#
        client?.urlProtocol(self, didReceive: response ?? URLResponse(), cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(body.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}

/// 局部接线：真实网络实现能经 CopyDateAPI 交出 Date；下载只认签名响应自己的 Date。
extension CopyResponseClockTests {
    func testApiClientPassesResponseDateThroughCopyDateAPI() async throws {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [CopyDateReplyProtocol.self]
        let client = ApiClient(
            identity: ClientIdentity(platform: "ios", appVersion: "1.2.0", build: "120", channel: "app_store"),
            context: {
                NetworkContext(privacy: PrivacyRaw.basic, environmentSettled: true, credentialsReadable: true,
                               update: UpdateRaw.supported, apiBaseURL: URL(string: "https://api.test.couli.invalid"))
            },
            tokens: MemorySessionTokens(),
            pendingKeys: PendingKeyStore(backend: MemoryPendingKeyBackend(), clock: { 0 }),
            configuration: configuration,
            clock: { CopyDateReplyProtocol.dateMillis - 299_000 },
            sleeper: { _ in }
        )
        // 与页面依赖相同：先只当作 MeApi 持有，再在运行时确认它具备带 Date 的局部能力。
        let api: any MeApi = client
        let dated = try XCTUnwrap(api as? any CopyDateAPI, "ApiClient 必须遵从 CopyDateAPI")

        // 用匿名可读的配置接口，不需要会话与设备凭据。
        let (result, date) = await dated.sendWithResponseDate(
            ApiCall(operationId: "getConfig"), isValid: { true }, sendAllowed: { true }, expected: nil
        )

        guard case .success = result else {
            XCTFail("本地应答应成功，实际为 \(result)")
            return
        }
        XCTAssertEqual(date, CopyDateReplyProtocol.dateMillis, "应交出响应头的 Date，不是本机时钟或空值")
    }

    func testOnlySignedResponseDateDecidesWhenListDateDiffersAndDeviceIsSlow() async throws {
        // 本机比列表响应慢 180 秒，签名响应又比列表响应晚 120 秒。
        let signedAfter: Int64 = 120
        let signedDate = serverNow + signedAfter * 1000
        let api = DatedCopiesAPI()
        env.routes = [PersonalCopy.route]
        env.displayClock = serverNow - 180 * 1000
        let controller = makeController(api)

        let list = try success(["items": [[
            "copy_id": "ready", "generated_at": time(-600), "expires_at": time(600), "status": "ready",
        ]]])
        await api.queue(list, date: serverNow)
        controller.load()
        await settle { controller.phase == .loaded }
        let item = try XCTUnwrap(controller.rows.first)

        // 按签名 Date 刚好剩 300 秒；按列表 Date 剩 420 秒、按本机剩 600 秒，都会误拒绝。
        let valid = try success(["url": endpoint, "url_expires_at": time(signedAfter + 300)])
        await api.queue(valid, date: signedDate)
        controller.download(item)
        await settle { controller.busy == nil }
        XCTAssertEqual(received.map(\.absoluteString), [endpoint], "签名 Date 后刚好 300 秒过期的链接应有效")

        // 按签名 Date 已到期；按列表 Date 还剩 120 秒、按本机刚好剩 300 秒，都会误放行。
        received = []
        let expired = try success(["url": endpoint, "url_expires_at": time(signedAfter)])
        await api.queue(expired, date: signedDate)
        controller.download(item)
        XCTAssertEqual(controller.busy, item.id, "第二次点击也应发出签名请求")
        await settle { controller.busy == nil }
        XCTAssertEqual(received, [], "签名 Date 时已到期的链接应拒绝")

        let operations = await api.operations
        XCTAssertEqual(operations, [PersonalCopy.list, PersonalCopy.download, PersonalCopy.download])
        XCTAssertNil(controller.document)
    }
}
