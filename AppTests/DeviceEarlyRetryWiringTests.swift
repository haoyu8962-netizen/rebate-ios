import ClientCore
import Config
@testable import Couli
import CouliNetwork
import Foundation
import Privacy
import SecureStore
import Session
import XCTest

/// BR-ID-11「设备注册提前补一次」在 App 真实组合处的接线：请求管线 / 网络恢复 → PrivacyController → 隐私闸门 → 设备注册表。
/// 只有网络监听与本机假服务是替身。
@MainActor
final class DeviceEarlyRetryWiringTests: XCTestCase {
    private var suiteName = ""
    private var defaults: UserDefaults!

    override func setUpWithError() throws {
        suiteName = "DeviceEarlyRetryWiringTests.\(UUID().uuidString)"
        defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        AppStubProtocol.reset()
    }

    override func tearDown() {
        defaults.removePersistentDomain(forName: suiteName)
        AppStubProtocol.reset()
    }

    private struct FixedIdentifier: DeviceIdentifierReading {
        @MainActor
        func readIdentifier() -> String? {
            "E621E1F8-C36C-495A-93FC-0C247A3E6E5F"
        }
    }

    private final class Recovery: NetworkRecoveryMonitoring {
        var starts = 0
        var stops = 0
        var onRecovered: (() -> Void)?

        func start(onRecovered: @escaping () -> Void) {
            starts += 1
            self.onRecovered = onRecovered
        }

        func stop() {
            stops += 1
            onRecovered = nil
        }
    }

    @MainActor
    private final class Fixture {
        let network: AppNetwork
        let recovery = Recovery()
        /// 闸门核对「是否被限流」的次数：只有提前补的入口会问，用它确认时机真的送到了闸门。
        var heldChecks = 0
        private(set) var privacy: PrivacyController!
        private let update = UpdateFixtures.makeUpdate()
        private let environment: EnvironmentStore

        init(defaults: UserDefaults) {
            let tokens = MemorySessionTokens()
            let cleaners = [SessionTokensCleaner(tokens: tokens)]
            let withdrawal = EnvironmentSwitchCleanerRegistry(cleaners: cleaners)
            let environmentSwitch = EnvironmentSwitchCleanerRegistry(cleaners: cleaners)
            let store = MemoryPrivacyStore()
            let runner = WithdrawalCleanupRunner(store: store, registry: withdrawal)
            let network = AppNetwork(
                tokens: tokens,
                pendingBackend: MemoryPendingKeyBackend(),
                deviceStore: DeviceIdentityStore(store: MemorySecureStore()),
                identifierReader: FixedIdentifier(),
                withdrawalRegistry: withdrawal,
                environmentRegistry: environmentSwitch,
                credentialsReadable: { runner.credentialsReadable },
                configuration: AppStubProtocol.configuration()
            )
            self.network = network
            environment = EnvironmentStore(defaultEnvironment: .test, defaults: defaults, registry: environmentSwitch)
            privacy = PrivacyController(
                store: store, clock: { 1 }, bundledPolicyVersion: "1", withdrawalRunner: runner,
                deviceRegistration: { done in network.registerDevice(done: done) },
                deviceRetryHeld: { [unowned self] in
                    heldChecks += 1
                    return network.registry.rateLimited
                },
                networkRecovery: recovery
            )
            network.attach(environment: environment, privacy: privacy, update: update)
        }
    }

    private func wait(_ message: String, until done: () -> Bool) async {
        for _ in 0..<400 where !done() {
            try? await Task.sleep(nanoseconds: 5_000_000)
        }
        XCTAssertTrue(done(), message)
    }

    /// 首次打开并同意，第一次注册失败，开始等退避；之后服务恢复正常。
    private func consentedWithFailedRegistration() async -> Fixture {
        AppStubProtocol.install { _ in
            .json(status: 500, body: "{\"code\":50001,\"msg\":\"\",\"data\":null,\"trace_id\":\"t\"}")
        }
        let fixture = Fixture(defaults: defaults)
        XCTAssertEqual(fixture.recovery.starts, 0, "同意前不监听网络")
        fixture.privacy.agree()
        await wait("第一次注册失败后开始监听") { fixture.recovery.starts == 1 }
        XCTAssertNil(fixture.network.registry.deviceId)
        AppStubProtocol.install { request in
            let data = request.path == "/v1/devices"
                ? "{\"device_id\":\"device-1\",\"install_secret\":\"test-only.install.one\"}" : "{}"
            return .json(status: 200, body: "{\"code\":0,\"msg\":\"\",\"data\":\(data),\"trace_id\":\"t\"}")
        }
        return fixture
    }

    func testLoginTapWithoutADeviceReachesTheGate() async {
        let fixture = await consentedWithFailedRegistration()
        let call = ApiCall(operationId: "sendSmsCode", body: "{\"purpose\":\"login\"}")

        let blocked = await fixture.network.client.send(call)
        XCTAssertEqual(blocked, .localReject(reason: LocalRejectReason.deviceNotReady))
        await wait("点登录的时机送到了闸门") { fixture.heldChecks == 1 }
        await wait("设备注册成功") { fixture.network.registry.deviceId == "device-1" }

        let sent = await fixture.network.client.send(call)
        XCTAssertNil(sent.notSentReason, "\(sent)")
        // #24 test-change：注册成功还会补首启同意，业务请求无需等补报完成。
        await wait("补报首启同意") { AppStubProtocol.requests.contains { $0.path == "/v1/consents" } }
        let paths = AppStubProtocol.requests.map(\.path)
        XCTAssertEqual(Array(paths.prefix(2)), ["/v1/devices", "/v1/devices"])
        XCTAssertEqual(paths.dropFirst(2).sorted(), ["/v1/auth/sms-codes", "/v1/consents"])
    }

    func testNetworkRecoveryRegistersAndWithdrawalStopsMonitoring() async {
        let fixture = await consentedWithFailedRegistration()

        fixture.recovery.onRecovered?()
        XCTAssertEqual(fixture.heldChecks, 1)
        await wait("设备注册成功") { fixture.network.registry.deviceId == "device-1" }
        await wait("补报首启同意") { AppStubProtocol.requests.count >= 3 }
        let requests = AppStubProtocol.requests
        XCTAssertEqual(requests.map(\.path), ["/v1/devices", "/v1/devices", "/v1/consents"])
        XCTAssertEqual(requests.last?.header("X-Device-Id"), "device-1")
        XCTAssertNil(requests.last?.header("Authorization"))
        XCTAssertNil(fixture.privacy.pendingFirstConsent)

        fixture.privacy.withdraw()
        XCTAssertEqual(fixture.recovery.stops, 1)
        XCTAssertNil(fixture.recovery.onRecovered)
        XCTAssertNil(fixture.network.registry.deviceId)
    }
}
