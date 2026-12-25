import ClientCore
import Config
@testable import Couli
import CouliNetwork
import Foundation
import Privacy
import Router
import SecureStore
import Session
import XCTest

/// 埋点真实上报的 App 接线：同意之后才有请求，受理才删，撤回同意当场停。全部对本地假服务。
@MainActor
final class AppEventsUploaderTests: XCTestCase {
    private static let path = "/v1/events"
    private var suiteName = ""
    private var defaults: UserDefaults!
    private var directory: URL!
    private var kept: [AnyObject] = []

    override func setUpWithError() throws {
        suiteName = "AppEventsUploaderTests.\(UUID().uuidString)"
        defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        directory = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent(suiteName)
        AppStubProtocol.reset()
    }

    override func tearDown() {
        defaults.removePersistentDomain(forName: suiteName)
        try? FileManager.default.removeItem(at: directory)
        kept = []
        AppStubProtocol.reset()
    }

    private struct FixedReader: DeviceIdentifierReading {
        @MainActor
        func readIdentifier() -> String? {
            "E621E1F8-C36C-495A-93FC-0C247A3E6E5F"
        }
    }

    private final class IdleTicker: RepeatingTicker {
        func start(intervalMillis _: Int64, tick _: @escaping () -> Void) {}
        func stop() {}
    }

    private struct TestApp {
        let tracker: AppTracker
        let privacy: PrivacyController
        let network: AppNetwork
    }

    private func makeApp(consented: Bool) -> TestApp {
        let tokens = MemorySessionTokens()
        let withdrawal = EnvironmentSwitchCleanerRegistry(cleaners: [SessionTokensCleaner(tokens: tokens)])
        let switching = EnvironmentSwitchCleanerRegistry(cleaners: [SessionTokensCleaner(tokens: tokens)])
        let store = MemoryPrivacyStore()
        if consented {
            store.decisionRaw = "consented"
            store.consentedVersion = "1"
        }
        let runner = WithdrawalCleanupRunner(store: store, registry: withdrawal)
        let network = AppNetwork(
            tokens: tokens, pendingBackend: MemoryPendingKeyBackend(),
            deviceStore: DeviceIdentityStore(store: MemorySecureStore()), identifierReader: FixedReader(),
            withdrawalRegistry: withdrawal, environmentRegistry: switching,
            credentialsReadable: { runner.credentialsReadable }, configuration: AppStubProtocol.configuration()
        )
        let environment = EnvironmentStore(defaultEnvironment: .test, defaults: defaults, registry: switching)
        let privacy = PrivacyController(
            store: store, clock: { 1 }, bundledPolicyVersion: "1", withdrawalRunner: runner,
            deviceRegistration: { done in network.registerDevice(done: done) }
        )
        let update = UpdateFixtures.makeUpdate()
        network.attach(environment: environment, privacy: privacy, update: update)
        let tracker = AppTracker(
            privacy: privacy, update: update, network: network, environmentReady: { true },
            credentialsReadable: { runner.credentialsReadable },
            file: ClientFile(name: AppTracker.fileName, baseDirectory: directory),
            withdrawalRegistry: withdrawal, environmentRegistry: switching, ticker: IdleTicker()
        )
        update.on10405(minSupported: nil) // 强更检查有了结论才上报
        kept = [environment, update]
        tracker.startIfReady()
        return TestApp(tracker: tracker, privacy: privacy, network: network)
    }

    private func install(events: @escaping () -> AppStubProtocol.Reply) {
        AppStubProtocol.install { request in
            switch request.path {
            case "/v1/devices":
                .json(
                    status: 200,
                    body: "{\"code\":0,\"msg\":\"\",\"data\":{\"device_id\":\"device-app-1\","
                        + "\"install_secret\":\"test-only.install.app-1\"},\"trace_id\":\"t\"}"
                )
            case Self.path:
                events()
            default:
                .json(status: 200, body: Self.envelope(0))
            }
        }
    }

    private static func envelope(_ code: Int) -> String {
        "{\"code\":\(code),\"msg\":\"\",\"data\":{},\"trace_id\":\"t\"}"
    }

    private var sent: [AppStubProtocol.Recorded] {
        AppStubProtocol.requests.filter { $0.path == Self.path }
    }

    private func wait(_ what: String, until done: () -> Bool) async {
        for _ in 0..<400 where !done() {
            try? await Task.sleep(nanoseconds: 5_000_000)
        }
        XCTAssertTrue(done(), what)
    }

    func testAcceptedBatchLeavesTheQueue() async {
        install { .json(status: 200, body: Self.envelope(0)) }
        let app = makeApp(consented: true)
        await wait("设备已注册") { app.network.registry.deviceId != nil }
        XCTAssertTrue(app.tracker.track(ClientEvents.appLaunch(page: "Home")))
        app.tracker.queue?.flush()
        await wait("受理后出队") { app.tracker.queue?.queueSize == 0 }
        XCTAssertEqual(sent.count, 1)
        XCTAssertEqual(sent.first?.header("X-Device-Id"), "device-app-1")
        XCTAssertNil(sent.first?.header("Authorization"), "游客批次不带令牌")
    }

    func testRateLimitedBatchStaysAndPauses() async {
        install { .json(status: 429, body: Self.envelope(42901)) }
        let app = makeApp(consented: true)
        await wait("设备已注册") { app.network.registry.deviceId != nil }
        XCTAssertTrue(app.tracker.track(ClientEvents.appLaunch(page: "Home")))
        app.tracker.queue?.flush()
        await wait("结果已回来") { sent.count == 1 && app.tracker.queue?.outstandingTickets == 0 }
        app.tracker.queue?.flush()
        try? await Task.sleep(nanoseconds: 50_000_000)
        XCTAssertEqual(sent.count, 1, "限流期内不再发")
        XCTAssertEqual(app.tracker.queue?.queueSize, 1, "事件留着")
    }

    func testNothingBeforeConsentAndWithdrawalStopsAtOnce() async {
        install { .hold }
        let app = makeApp(consented: false)
        XCTAssertFalse(app.tracker.track(ClientEvents.appLaunch(page: "Home")), "同意前不采集")
        app.privacy.agree()
        await wait("设备已注册") { app.network.registry.deviceId != nil }
        XCTAssertTrue(app.tracker.track(ClientEvents.appLaunch(page: "Home")))
        app.tracker.queue?.flush()
        await AppStubProtocol.waitUntilHeld()
        XCTAssertEqual(sent.count, 1)

        app.privacy.withdraw()
        XCTAssertEqual(app.tracker.queue?.queueSize, 0)
        XCTAssertEqual(app.tracker.queue?.outstandingTickets, 0)
        await wait("在途请求被取消") { AppStubProtocol.wasCancelled }
        XCTAssertFalse(app.tracker.track(ClientEvents.appLaunch(page: "Home")), "撤回后不采集")
    }

    /// 停多久：限流不短于 60 秒、按服务端给的更长的来；没发出的不停；其他失败停一个定时周期。
    func testPauseLength() {
        func failure(_ code: Int, _ disable: Int64?) -> ApiResult {
            .failure(
                code: code, msg: "", data: nil, traceId: nil,
                effect: ErrorEffect(code: code, kind: .genericError, disableMillis: disable), idempotencyKey: nil
            )
        }
        func broken(_ status: Int?) -> ApiResult {
            .transportFailure(kind: "no_envelope", httpStatus: status, idempotencyKey: nil, pendingKeyUnknown: false)
        }
        XCTAssertEqual(AppEventsUploader.pauseMillis(failure(42901, 5000)), 60000)
        XCTAssertEqual(AppEventsUploader.pauseMillis(failure(42901, 90000)), 90000)
        XCTAssertEqual(AppEventsUploader.pauseMillis(broken(429)), 60000)
        XCTAssertEqual(AppEventsUploader.pauseMillis(broken(502)), 10000)
        XCTAssertEqual(AppEventsUploader.pauseMillis(failure(50001, nil)), 10000)
        XCTAssertEqual(AppEventsUploader.pauseMillis(.localReject(reason: "account_mismatch")), 0)
    }
}
