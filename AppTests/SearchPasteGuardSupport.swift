import Clipboard
import Config
@testable import Couli
import CouliNetwork
import Foundation
import Privacy
import Router
import Search
import XCTest

/// 两个端点共用请求记录，连被另一轮取代的调用也计数。只给本地答复，不读系统剪贴板。
@MainActor
final class PasteGuardAPI: ParseApi, SearchApi {
    private(set) var calls: [ApiCall] = []
    var parseReply: ApiResult = PasteGuardAPI.failure(30132)
    var searchReply: ApiResult = .success(
        data: Data(#"{"items":[],"fallback_items":[],"has_more":false,"next_cursor":null}"#.utf8),
        traceId: nil, idempotencyKey: nil
    )
    var holdNextSearch = false
    private(set) var held: CheckedContinuation<Void, Never>?

    static func failure(_ code: Int) -> ApiResult {
        .failure(code: code, msg: "", data: nil, traceId: nil,
                 effect: ErrorEffect(code: code, kind: .toast), idempotencyKey: nil)
    }

    func replyWithRows(_ rows: [[String: Any]]) throws {
        let data = try JSONSerialization.data(withJSONObject: ["results": rows])
        parseReply = .success(data: data, traceId: nil, idempotencyKey: nil)
    }

    func release() {
        holdNextSearch = false
        let pending = held
        held = nil
        pending?.resume()
    }

    func send(_ call: ApiCall, isValid: @escaping @Sendable () -> Bool) async -> ApiResult {
        calls.append(call)
        if call.operationId == "searchProducts", holdNextSearch {
            holdNextSearch = false
            await withCheckedContinuation { held = $0 }
        }
        guard isValid() else { return .localReject(reason: LocalRejectReason.callCancelled) }
        switch call.operationId {
        case "parseInput": return parseReply
        case "searchProducts": return searchReply
        default:
            XCTFail("意外的请求 \(call.operationId)")
            return .localReject(reason: LocalRejectReason.callCancelled)
        }
    }

    func send(
        _ call: ApiCall, isValid: @escaping @Sendable () -> Bool, expected _: RequestOwnership?
    ) async -> ApiResult {
        await send(call, isValid: isValid)
    }

    /// 解 JSON 后比较整个上传对象，不能漏掉转义的 URL 或藏在其它字段的原文。
    func assertParse(_ expected: String, file: StaticString = #filePath, line: UInt = #line) throws {
        XCTAssertEqual(calls.map(\.operationId), ["parseInput"], file: file, line: line)
        let call = try XCTUnwrap(calls.first, file: file, line: line)
        XCTAssertNil(call.query, file: file, line: line)
        XCTAssertTrue(call.pathParams.isEmpty, file: file, line: line)
        XCTAssertTrue(call.summary.isEmpty, file: file, line: line)
        let body = try XCTUnwrap(call.body, file: file, line: line)
        let object = try JSONSerialization.jsonObject(with: Data(body.utf8))
        XCTAssertEqual(object as? [String: String], ["scene": "clipboard", "text": expected], file: file, line: line)
    }

    func assertSearch(
        _ keyword: String, platform: String, after: Int = 0, file: StaticString = #filePath, line: UInt = #line
    ) throws {
        let searches = calls.dropFirst(after).filter { $0.operationId == "searchProducts" }
        XCTAssertEqual(searches.count, 1, file: file, line: line)
        let call = try XCTUnwrap(searches.first, file: file, line: line)
        XCTAssertNil(call.body, file: file, line: line)
        XCTAssertTrue(call.pathParams.isEmpty, file: file, line: line)
        let query = try XCTUnwrap(call.query, file: file, line: line)
        let items = try XCTUnwrap(URLComponents(string: "?\(query)")?.queryItems, file: file, line: line)
        XCTAssertEqual(items.filter { $0.name == "q" }.compactMap(\.value), [keyword], file: file, line: line)
        XCTAssertEqual(items.filter { $0.name == "platform" }.compactMap(\.value), [platform], file: file, line: line)
        XCTAssertTrue(items.allSatisfy {
            $0.name == "q" || $0.name == "platform" || ($0.name == "sort" && $0.value == "relevance")
        }, file: file, line: line)
    }
}

/// 用生产路由、搜索执行器、粘贴票据和查返利半屏。只替换系统剪贴板、网络和平台配置。
@MainActor
struct PasteGuardPage {
    let routing: AppRouting
    let system: FakeSystemClipboard
    let clipboard: AppClipboard
    let api: PasteGuardAPI
    let page: SearchPageConfig
    let id: UUID

    init(defaults: UserDefaults, jdSearch: Bool, config: String, purchase: PurchaseStatusSource?) throws {
        let environment = EnvironmentStore(defaultEnvironment: .test, defaults: defaults, registry: .init(cleaners: []))
        let store = MemoryPrivacyStore()
        store.decisionRaw = "consented"
        store.consentedVersion = "1"
        let privacy = PrivacyController(store: store, clock: { 1 }, bundledPolicyVersion: "1")
        let routing = AppRouting(environment: environment, privacy: privacy, update: UpdateFixtures.makeUpdate())
        self.routing = routing
        routing.shellAppeared()
        system = FakeSystemClipboard()
        api = PasteGuardAPI()
        clipboard = AppClipboard(
            system: system, store: MemoryClipboardHashStore(), api: api, router: routing.router,
            deps: AppClipboard.Deps(
                privacy: { .consented }, privacyPrompting: { false }, forceUpdate: { false },
                configJson: { config }, guest: { true }, sessionGeneration: { 1 }, networkEpoch: { 1 }
            )
        )
        clipboard.purchaseSource = purchase
        clipboard.sceneActive()
        routing.router.open(RouteRequest(route: "Search", from: .inApp))
        let destination = try XCTUnwrap(routing.router.path.last)
        id = destination.id
        let controller = SearchController(api: api, config: nil, layers: {
            ["current": ["taobao": "on", "jd": jdSearch ? "on" : "off", "pdd": "off"]]
        })
        page = SearchPageConfig(controller: controller, history: SearchHistory(), texts: AppSearchTexts(),
                                initialQuery: nil, initialPlatform: "taobao", purchase: purchase)
        clipboard.installSearchPaste(page, id: id)
        page.start()
        XCTAssertEqual(destination.route, "Search")
        XCTAssertEqual(controller.snapshot.platform, "taobao")
    }

    func stage(_ raw: String, file: StaticString = #filePath, line: UInt = #line) throws {
        let deliver = try XCTUnwrap(clipboard.beginSearchPaste(page, id: id), file: file, line: line)
        deliver(raw)
        XCTAssertEqual(page.input, raw, file: file, line: line)
        XCTAssertEqual(page.state().input, "", file: file, line: line)
        XCTAssertEqual(clipboard.readCount, 1, file: file, line: line)
        XCTAssertEqual(clipboard.parseCount, 0, file: file, line: line)
        XCTAssertEqual(page.controller.snapshot.queryRound, 0, file: file, line: line)
        XCTAssertTrue(page.history.keywords.isEmpty, file: file, line: line)
        XCTAssertTrue(api.calls.isEmpty, file: file, line: line)
    }

    func finish() async {
        await clipboard.waitForParse()
        await waitUntil("关键词请求没有结束") { page.controller.inFlightCount == 0 }
        XCTAssertLessThanOrEqual(clipboard.readCount, 1, "确认、纠错或重试不能再次读取剪贴板")
        XCTAssertEqual(system.writes, 0)
    }

    func assertNoKeyword(file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertFalse(api.calls.contains { $0.operationId == "searchProducts" }, file: file, line: line)
        XCTAssertEqual(page.controller.snapshot.queryRound, 0, file: file, line: line)
        XCTAssertEqual(page.state().conditions.keyword, "", file: file, line: line)
        XCTAssertEqual(page.state().input, "", file: file, line: line)
        XCTAssertTrue(page.history.keywords.isEmpty, file: file, line: line)
        XCTAssertEqual(routing.router.path.map(\.id), [id], file: file, line: line)
    }
}
