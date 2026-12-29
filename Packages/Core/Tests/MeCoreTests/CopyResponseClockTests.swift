import CouliNetwork
import Foundation
@testable import MeCore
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
