@testable import Couli
import Foundation
import Update
import XCTest

@MainActor
final class NetworkUpdateCheckerTests: MeTestCase {
    private let path = "/v1/app-versions/check"
    private let payload = """
    {"latest_version":"2.0.0","min_supported_version":"1.1.0","recommended_version":null,
     "update_title":"请更新","update_notes":"修复","store_url":"https://example.invalid/ignored",
     "default_store":"appstore","stores":[{"store":"appstore","listed_version":"2.0.0"}]}
    """

    func testProductionCheckerUsesContractAndHonorsPrivacy() async throws {
        let fixture = make()
        script.ok("GET " + path, payload)
        let update = AppUpdate.makeDistribution(network: fixture.network, config: fixture.config, defaults: defaults)
        update.conditionsChanged(environmentSettled: false, consented: true, basicMode: false)
        update.conditionsChanged(environmentSettled: true, consented: false, basicMode: true)
        XCTAssertFalse(update.coldStartIssued)
        XCTAssertTrue(requests("GET", path).isEmpty)
        update.conditionsChanged(environmentSettled: true, consented: true, basicMode: false)
        await waitUntil("未完成版本检查") { !update.gate.isChecking }
        XCTAssertEqual(update.ui.status, .belowMin)
        XCTAssertEqual(update.ui.targetVersion, "1.1.0")
        XCTAssertEqual(update.ui.result?.updateTitle, "请更新")
        XCTAssertEqual(update.ui.result?.listedVersion(of: "appstore"), "2.0.0")
        let calls = requests("GET", path)
        XCTAssertEqual(calls.count, 1)
        let call = try XCTUnwrap(calls.first)
        XCTAssertEqual(call.header("X-Platform"), "ios")
        XCTAssertEqual(call.header("X-Channel"), "appstore")
        XCTAssertEqual(call.header("X-App-Version"), AppRouting.appVersion)
        XCTAssertNil(call.header("Authorization"))
        XCTAssertNil(call.header("X-Sign"))
        update.enteredForeground()
        XCTAssertEqual(requests("GET", path).count, 1)
    }

    func testVersionCheckWaitsForInitialDeviceAndConsumesOneRegistrationNotification() async throws {
        let device = WithdrawSwitchableDevice()
        device.set(.missing)
        let fixture = MeAppFixture.make(suiteName: suiteName, defaults: defaults, account: nil, device: device)
        script.ok("GET " + path, payload)
        let update = AppUpdate.makeDistribution(network: fixture.network, config: fixture.config, defaults: defaults)
        update.conditionsChanged(environmentSettled: true, consented: true, basicMode: false)
        await waitUntil("设备未就绪时应在本地结束") { !update.gate.isChecking }
        XCTAssertTrue(requests("GET", path).isEmpty)
        device.set(.readable)
        fixture.network.onRegisteredForVersionCheck?()
        fixture.network.onRegisteredForVersionCheck?()
        await waitUntil("注册后未补查版本") { update.ui.status == .belowMin }
        XCTAssertEqual(requests("GET", path).count, 1)
        let sent = try XCTUnwrap(requests("GET", path).first)
        XCTAssertEqual(sent.header("X-Device-Id"), "device-fixture-0001")
        XCTAssertNil(sent.header("Authorization"))
    }

    func testRegistrationCallbackCannotRestartChecksInBasicMode() async {
        let device = WithdrawSwitchableDevice()
        device.set(.missing)
        let fixture = MeAppFixture.make(suiteName: suiteName, defaults: defaults, account: nil, device: device)
        let update = AppUpdate.makeDistribution(network: fixture.network, config: fixture.config, defaults: defaults)
        update.conditionsChanged(environmentSettled: true, consented: true, basicMode: false)
        await waitUntil("等待首次检查结束") { !update.gate.isChecking }
        update.conditionsChanged(environmentSettled: true, consented: false, basicMode: true)
        device.set(.readable)
        fixture.network.onRegisteredForVersionCheck?()
        await settle()
        XCTAssertTrue(requests("GET", path).isEmpty)
    }

    func testBadResponseDoesNotRemovePersistedMinimum() async {
        let fixture = make()
        script.ok("GET " + path, "{}")
        let update = AppUpdate.makeDistribution(network: fixture.network, config: fixture.config, defaults: defaults)
        update.on10405(minSupported: "1.3.0")
        update.conditionsChanged(environmentSettled: true, consented: true, basicMode: false)
        await waitUntil("未收到坏响应") { update.gate.lastCheckFailed }
        XCTAssertEqual(update.ui.status, .belowMin)
    }

    func testMissingAndMalformedFieldsAreDifferentFromNull() throws {
        let valid = payload.replacingOccurrences(of: #""1.1.0""#, with: "null")
            .replacingOccurrences(of: #""listed_version":"2.0.0""#, with: #""listed_version":null"#)
        let value = try XCTUnwrap(NetworkUpdateChecker.parse(
            Data(valid.utf8),
            appUpdate: #"{"recheck_interval_sec":90}"#
        ))
        XCTAssertNil(value.minSupported)
        XCTAssertNil(value.recommended)
        XCTAssertTrue(value.stores.isEmpty)
        XCTAssertEqual(value.recheckIntervalSec, 90)
        for invalid in [
            payload.replacingOccurrences(of: "min_supported_version", with: "missing_minimum"),
            payload.replacingOccurrences(of: "recommended_version", with: "missing_recommended"),
            payload.replacingOccurrences(of: "listed_version", with: "missing_listing"),
            payload.replacingOccurrences(of: "1.1.0", with: "01.1.0"),
            payload.replacingOccurrences(of: "2.0.0", with: "2.0"),
            payload.replacingOccurrences(of: #""default_store":"appstore""#, with: #""default_store":"other""#),
            payload.replacingOccurrences(of: "]", with: #",{"store":"appstore","listed_version":null}]"#),
        ] {
            XCTAssertNil(NetworkUpdateChecker.parse(Data(invalid.utf8), appUpdate: nil))
        }
        for bad in ["{}", "null", #"{"recheck_interval_sec":0}"#, #"{"recheck_interval_sec":9999999999999}"#] {
            XCTAssertEqual(NetworkUpdateChecker.parse(Data(payload.utf8), appUpdate: bad)?.recheckIntervalSec,
                           UpdateGate.defaultRecheckIntervalSec)
        }
    }

    func testStoreDestinationCannotBeChangedByResponse() {
        let access = AppStoreAccess(productID: AppStoreAccess.bundledProductID)
        XCTAssertEqual(access.installSource, "appstore")
        XCTAssertEqual(access.detailURL("appstore")?.absoluteString, "https://apps.apple.com/app/id6852006906")
        XCTAssertNil(access.detailURL("https://example.invalid/ignored"))
        XCTAssertNil(access.detailURL("huawei"))
        XCTAssertNil(AppStoreAccess(table: [], productID: "6852006906").detailURL("appstore"))
        for id in ["", "0", "-123", "001", "6852006906?other=1", "123/../other"] {
            XCTAssertNil(AppStoreAccess(productID: id).detailURL("appstore"))
        }
    }
}
