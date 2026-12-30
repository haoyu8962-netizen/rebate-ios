@testable import Couli
import Foundation
@testable import Login
import XCTest

@MainActor
private final class NumberAuthenticationStub: AliyunCarrierSDK {
    var setup: Reply?
    var permitted: [@MainActor () -> Bool] = []
    var prefetch: [Reply] = []
    var authorize: [Reply] = []
    var alternate: (@MainActor (CarrierPageAction) -> Void)?
    var dismissals = 0
    var now: Int64 = 1_700_000_000_000
    var choices: [CarrierLoginChoice] = []
    var readiness: [Bool] = []

    func configure(complete: @escaping Reply) {
        setup = complete
    }

    func accelerate(seconds: TimeInterval, allowed: @escaping @MainActor () -> Bool, complete: @escaping Reply) {
        XCTAssertEqual(seconds, 3)
        permitted.append(allowed)
        prefetch.append(complete)
    }

    func authorize(_: CarrierLoginPresentation, timeout: TimeInterval,
                   action: @escaping @MainActor (CarrierPageAction) -> Void, complete: @escaping Reply) {
        XCTAssertEqual(timeout, 3)
        alternate = action
        authorize.append(complete)
    }

    func send(_ code: String, checked: Any? = nil, token: String? = nil) {
        var result: [AnyHashable: Any] = ["resultCode": code]
        result["isChecked"] = checked
        result["token"] = token
        authorize.last?(result)
    }

    func dismiss() {
        dismissals += 1
        send("700020")
    }
}

@MainActor
final class AliyunCarrierLoginTests: XCTestCase {
    private let versions = LegalVersions(privacy: 1, agreement: 9)

    private func open(_ sdk: NumberAuthenticationStub, provider: AliyunCarrierLogin, presented: Bool = true) {
        provider.prepare { [weak sdk] in sdk?.readiness.append($0) }
        sdk.setup?(["resultCode": "600000"])
        sdk.prefetch.last?(["resultCode": 600000])
        provider.present(CarrierLoginPresentation(model: nil, versions: versions, previousMethod: "carrier_one_tap",
                                                  alternateProviders: ["apple"])) { [weak sdk] in sdk?.choices
            .append($0)
        }
        if presented {
            sdk.send("600001")
        }
    }

    // #24 test-change：检测运行环境的回调不能在页面消失或新一轮准备时继续旧的预取。
    func testLateEnvironmentCheckCannotInitiatePrefetchForAnotherPage() throws {
        let sdk = NumberAuthenticationStub()
        let provider = AliyunCarrierLogin(sdk: sdk)
        sdk.setup?(["resultCode": "600000"])
        provider.prepare { [weak sdk] in sdk?.readiness.append($0) }
        let old = try XCTUnwrap(sdk.permitted.first)
        XCTAssertTrue(old())
        provider.dismiss()
        XCTAssertFalse(old())
        provider.prepare { [weak sdk] in sdk?.readiness.append($0) }
        let current = try XCTUnwrap(sdk.permitted.last)
        XCTAssertFalse(old())
        XCTAssertTrue(current())
        sdk.prefetch.first?(["resultCode": "600000"])
        XCTAssertTrue(sdk.readiness.isEmpty)
        sdk.prefetch.last?(["resultCode": "600000"])
        XCTAssertEqual(sdk.readiness, [true])
        XCTAssertFalse(current())
        provider.dismiss()
    }

    func testConfigurationWaitsForPageAndFailedPrefetchDoesNotPresent() {
        let sdk = NumberAuthenticationStub()
        let provider = AliyunCarrierLogin(sdk: sdk)
        sdk.setup?(["resultCode": "600000"])
        XCTAssertTrue(sdk.prefetch.isEmpty)
        provider.prepare { sdk.readiness.append($0) }
        XCTAssertEqual(sdk.prefetch.count, 1)
        sdk.prefetch.first?(["resultCode": "600015"])
        sdk.prefetch.first?(["resultCode": "600000"])
        XCTAssertTrue(sdk.authorize.isEmpty)
        XCTAssertEqual(sdk.readiness, [false])
        provider.dismiss()
        XCTAssertEqual(sdk.dismissals, 0)
    }

    func testTimeoutDuringSetupAndInvalidConfigurationCannotStartPrefetch() {
        for timeout in [false, true] {
            let sdk = NumberAuthenticationStub()
            let provider = AliyunCarrierLogin(sdk: sdk)
            provider.prepare { sdk.readiness.append($0) }
            XCTAssertTrue(sdk.prefetch.isEmpty)
            if timeout {
                provider.dismiss()
            }
            sdk.setup?(["resultCode": timeout ? "600000" : "600017"])
            sdk.setup?(["resultCode": "600000"])
            XCTAssertEqual(sdk.readiness, timeout ? [] : [false])
            XCTAssertTrue(sdk.prefetch.isEmpty)
        }
    }

    func testTickTimeIsKeptWhenLoginPressAndTokenAreLater() {
        let sdk = NumberAuthenticationStub()
        let provider = AliyunCarrierLogin(sdk: sdk, now: { sdk.now })
        open(sdk, provider: provider)
        let ticked = sdk.now
        sdk.send("700003")
        sdk.now += 1000
        sdk.send("700002", checked: true)
        sdk.now += 5000
        sdk.send("600000", token: "unit-test")
        sdk.send("600000", token: "second-test")
        provider.dismiss()
        provider.dismiss()
        XCTAssertEqual(sdk.choices.count, 1)
        guard case let .authorized(auth) = sdk.choices.first,
              case let .carrier(_, consent, agreed) = auth.consume(for: versions) else { return XCTFail("无有效授权") }
        XCTAssertEqual(consent, ticked)
        XCTAssertEqual(agreed, versions)
        XCTAssertEqual(sdk.dismissals, 1)
    }

    func testConfirmTimeRequiresTheVisibleConfirmationSheet() {
        let sdk = NumberAuthenticationStub()
        let provider = AliyunCarrierLogin(sdk: sdk, now: { sdk.now })
        open(sdk, provider: provider)
        sdk.send("700002", checked: false)
        sdk.send("700006")
        sdk.send("700009")
        sdk.now += 5000
        let clicked = sdk.now
        sdk.send("700008")
        sdk.send("700007")
        sdk.now += 2000
        sdk.send("600000", token: "unit-test")
        guard case let .authorized(auth) = sdk.choices.first,
              case let .carrier(_, consent, _) = auth.consume(for: versions) else { return XCTFail("无有效授权") }
        XCTAssertEqual(consent, clicked)
    }

    func testNoTokenBeforePresentationNoImplicitConsentOrUncheckedLogin() {
        for scenario in 0..<10 {
            let sdk = NumberAuthenticationStub()
            let provider = AliyunCarrierLogin(sdk: sdk)
            open(sdk, provider: provider, presented: scenario != 0)
            switch scenario {
            case 0: sdk.send("700003", checked: true)
            case 1: sdk.send("700004")
            case 2: sdk.send("700002", checked: true)
            case 3: sdk.send("700008")
            case 4:
                sdk.send("700006")
                sdk.send("700007")
                sdk.send("700008")
            default:
                sdk.send("700003", checked: true)
                let values: [Any] = [false, 1, "true", true, true]
                sdk.send("700002", checked: values[scenario - 5])
                if scenario == 8 {
                    sdk.send("700003", checked: false)
                }
            }
            sdk.send("600000", token: scenario == 9 ? "" : "unit-test")
            XCTAssertEqual(sdk.choices.count, 1)
            guard case .otherPhone = sdk.choices.first else { return XCTFail("场景 \(scenario)") }
        }
    }

    func testEveryTerminalEventEndsOnceWithoutAnAuthorization() {
        for code in ["600002", "600011", "600013", "600014", "600015", "600021", "700000", "700001",
                     "700010", "700020", "unexpected"] {
            let sdk = NumberAuthenticationStub()
            let provider = AliyunCarrierLogin(sdk: sdk)
            open(sdk, provider: provider)
            sdk.send(code)
            sdk.send("600000", token: "unit-test")
            XCTAssertEqual(sdk.choices.count, 1)
            switch sdk.choices.first {
            case .otherPhone, .cancelled: break
            default: XCTFail(code)
            }
        }
    }

    func testOnlyOfferedProvidersAndAppDocumentsCanReplaceLogin() {
        let sdk = NumberAuthenticationStub()
        let provider = AliyunCarrierLogin(sdk: sdk)
        open(sdk, provider: provider)
        sdk.alternate?(.document("unlisted"))
        sdk.alternate?(.provider("wechat"))
        XCTAssertTrue(sdk.choices.isEmpty)
        sdk.alternate?(.provider("apple"))
        sdk.alternate?(.sms)
        guard case .provider("apple") = sdk.choices.first else { return XCTFail("未切换登录方式") }
        XCTAssertEqual(sdk.choices.count, 1)
    }

    func testAReopenedPageIgnoresCallbacksAndConsentFromPreviousInstance() {
        let sdk = NumberAuthenticationStub()
        let provider = AliyunCarrierLogin(sdk: sdk)
        open(sdk, provider: provider)
        sdk.send("700003", checked: true)
        sdk.send("700002", checked: true)
        let old = sdk.authorize.first
        let previousAction = sdk.alternate
        provider.dismiss()
        open(sdk, provider: provider)
        old?(["resultCode": "600000", "token": "old-test"])
        previousAction?(.help)
        XCTAssertTrue(sdk.choices.isEmpty)
        sdk.send("600000", token: "unit-test")
        guard case .otherPhone = sdk.choices.first else { return XCTFail("新页未重新同意") }
        XCTAssertEqual(sdk.choices.count, 1)
    }
}
