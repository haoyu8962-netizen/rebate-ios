import CouliNetwork
import Foundation
@testable import Login
import XCTest

@MainActor
private final class CarrierRecorder: CarrierLoginProvider {
    var prepares = 0
    var pages: [CarrierLoginPresentation] = []
    var dismissals = 0
    var ready: (@MainActor (Bool) -> Void)?
    var result: (@MainActor (CarrierLoginChoice) -> Void)?
    var onDismiss: (() -> Void)?

    func prepare(_ ready: @escaping @MainActor (Bool) -> Void) {
        prepares += 1
        self.ready = ready
    }

    func present(_ page: CarrierLoginPresentation, complete: @escaping @MainActor (CarrierLoginChoice) -> Void) {
        pages.append(page)
        result = complete
    }

    func dismiss() {
        dismissals += 1
        onDismiss?()
    }
}

/// APP-18 / AC-S1-183。未连接真实供应商，预取和授权分别由测试显式推进。
@MainActor
final class CarrierLoginTests: XCTestCase {
    private let versions = LegalVersions(privacy: 7, agreement: 11)
    private let changed = LegalVersions(privacy: 8, agreement: 11)
    private let instant: Int64 = 1_700_000_000_000

    private func page(_ recorder: CarrierRecorder, allowed: @escaping @MainActor () -> Bool = { true })
        -> LoginPageConfig {
        let env = LoginHarness()
        let config = LoginPageConfig(service: env.service, texts: BindKeyTexts())
        config.carrier = CarrierLoginSession(provider: recorder, allowed: allowed)
        config.previousMethod = "carrier_one_tap"
        return config
    }

    private func grant() throws -> CarrierAuthorization {
        try XCTUnwrap(CarrierAuthorization(token: "unit-test-only", versions: versions, agreedAt: instant))
    }

    func testNoConsentBadTokenOrInvalidDocumentVersionCannotAuthorize() {
        for value in [String(repeating: "x", count: 4097), "", "  ", "x y", "z\n", "t\u{0}"] {
            XCTAssertNil(CarrierAuthorization(token: value, versions: versions, agreedAt: instant))
        }
        for time in [nil, -1, 0, Int64.max] {
            XCTAssertNil(CarrierAuthorization(token: "unit", versions: versions, agreedAt: time))
        }
        XCTAssertNil(CarrierAuthorization(token: "unit", versions: .init(privacy: 1, agreement: 0), agreedAt: instant))
        let outsideContract = LegalVersions(privacy: Int(Int32.max) + 1, agreement: 1)
        XCTAssertNil(CarrierAuthorization(token: "unit", versions: outsideContract, agreedAt: instant))
    }

    func testOnlyTokenAndAgreedVersionsLeaveTheCarrierPage() throws {
        let auth = try grant()
        XCTAssertFalse(String(reflecting: auth).contains("unit-test-only"))
        let form = try XCTUnwrap(auth.consume(for: versions))
        XCTAssertNil(auth.consume(for: versions))
        XCTAssertFalse(String(describing: form).contains("unit-test-only"))
        XCTAssertFalse(String(reflecting: form).contains("unit-test-only"))
        let body = try XCTUnwrap(form.fields(legal: versions))
        XCTAssertEqual(Set(body.keys), ["legal_versions", "consent_at", "provider", "token"])
        XCTAssertEqual(body["legal_versions"] as? [String: Int], ["privacy": 7, "agreement": 11])
        XCTAssertEqual(body["consent_at"] as? String, LoginService.isoTime(instant))
        XCTAssertEqual(body["provider"] as? String, "carrier")
        XCTAssertEqual(body["token"] as? String, "unit-test-only")
        XCTAssertEqual(form.operation, "loginOneTap")
        XCTAssertEqual(form.method, "carrier_one_tap")
        XCTAssertNil(form.fields(legal: changed))
        let stale = try grant()
        XCTAssertNil(stale.consume(for: changed))
        XCTAssertNil(stale.consume(for: versions))
    }

    func testOnlyCarrierExchangeFailuresReturnSilentlyToSMS() throws {
        let carrier = try XCTUnwrap(grant().consume(for: versions))
        let sms = PhoneLoginForm.sms(phone: "test", code: "000000", consent: instant, restricted: false)
        for code in [20004, 50305] {
            XCTAssertTrue(carrier.returnsToSMS(code: code))
            XCTAssertFalse(sms.returnsToSMS(code: code))
        }
        for code in [20001, 44001, 42901, 10405] {
            XCTAssertFalse(carrier.returnsToSMS(code: code))
        }
        let body = try XCTUnwrap(sms.fields(legal: versions))
        XCTAssertEqual(Set(body.keys), ["phone", "code", "consent_at", "legal_versions"])
    }

    func testMissingContractKeepsPendingInviteAndSession() async throws {
        guard !ApiClient.supportsCarrierLogin else { throw XCTSkip("已接入一键登录契约") }
        LoginStubProtocol.install { _ in XCTFail("本地结束，不应联网")
            return .disconnect
        }
        let env = LoginHarness()
        let pending = PendingInviteCode()
        pending.set("AC2345")
        env.service.pendingInvite = pending
        let form = try XCTUnwrap(grant().consume(for: versions))
        let result = await env.service.submitPhone(form)
        XCTAssertEqual(result.stateRaw, LoginOutcome.useSMS)
        XCTAssertEqual(pending.peek(), "AC2345")
        XCTAssertNil(env.service.lastCommit)
        XCTAssertFalse(env.service.busy)
    }

    func testRestrictedExpiredUnapprovedAndUnpublishedNeverStart() {
        for scenario in 0..<5 {
            let recorder = CarrierRecorder()
            let config = page(recorder) { scenario != 0 }
            config.restricted = scenario == 1
            config.sessionExpired = scenario == 2
            if scenario == 3 {
                config.service.displayedLegal = { nil }
            }
            if scenario == 4 {
                config.service.displayedLegal = { .init(privacy: 1, agreement: -1) }
            }
            let model = LoginViewModel(config: config)
            model.appeared()
            if scenario == 2 {
                model.appeared()
                XCTAssertNotNil(model.toast)
            }
            XCTAssertEqual(recorder.prepares, 0)
            XCTAssertEqual(recorder.dismissals, 0)
        }
    }

    func testReadinessFailureTimeoutLeavingOrEditingWinsOverLatePrefetch() {
        for scenario in 0..<6 {
            let recorder = CarrierRecorder()
            let config = page(recorder)
            let model = LoginViewModel(config: config)
            model.appeared()
            switch scenario {
            case 0: recorder.ready?(false)
            case 1: config.carrier?.expire()
            case 2: model.disappeared()
            case 3: model.setPhone("1")
            case 4: model.toggleAgreement()
            default: config.service.displayedLegal = { nil }
            }
            recorder.ready?(true)
            model.appeared()
            XCTAssertEqual(recorder.prepares, 1)
            XCTAssertTrue(recorder.pages.isEmpty)
            XCTAssertEqual(recorder.dismissals, 1)
            XCTAssertFalse(model.submitting)
            XCTAssertEqual(model.phoneText, scenario == 3 ? "1" : "")
        }
    }

    func testOnceReadyPageIsNotSubjectToPrefetchDeadlineAndSendsOnlyOneSelection() {
        let recorder = CarrierRecorder()
        let config = page(recorder)
        var opened: [String] = []
        config.onAgreement = { opened.append($0) }
        config.onHelp = { XCTFail("重复回调") }
        let model = LoginViewModel(config: config)
        model.appeared()
        model.appeared()
        recorder.ready?(true)
        recorder.ready?(true)
        config.carrier?.expire()
        XCTAssertEqual(recorder.prepares, 1)
        XCTAssertEqual(recorder.pages.count, 1)
        XCTAssertEqual(recorder.pages.first?.versions, versions)
        XCTAssertEqual(recorder.pages.first?.previousMethod, "carrier_one_tap")
        XCTAssertEqual(recorder.pages.first?.alternateProviders, [])
        XCTAssertEqual(recorder.dismissals, 0)
        recorder.result?(.agreement("privacy"))
        recorder.result?(.help)
        XCTAssertEqual(opened, ["privacy"])
        XCTAssertEqual(recorder.dismissals, 1)
        XCTAssertFalse(model.agreed)
        XCTAssertFalse(model.submitting)
    }

    func testCarrierInviteBannerTracksOnlyTheLiveAppModel() throws {
        let recorder = CarrierRecorder()
        let config = page(recorder)
        let pending = PendingInviteCode()
        pending.set("K7M2QX")
        config.service.pendingInvite = pending
        var model: LoginViewModel? = LoginViewModel(config: config)
        model?.appeared()
        recorder.ready?(true)
        let options = try XCTUnwrap(recorder.pages.first)
        XCTAssertEqual(options.inviteBanner?.model.pendingInviteRow?.code, "K7M2QX")
        options.inviteBanner?.model.removePendingInvite()
        XCTAssertNil(pending.peek())
        pending.set("K7M3QX")
        XCTAssertEqual(options.inviteBanner?.model.pendingInviteRow?.code, "K7M3QX")
        model?.disappeared()
        model = nil
        XCTAssertNil(options.inviteBanner)
    }

    func testCancellationStaleResultReentrantDismissAndDocumentChangeAreIgnored() throws {
        for scenario in 0..<7 {
            let recorder = CarrierRecorder()
            let permitted = MutableBox(true)
            let config = page(recorder) { permitted.value }
            let model = LoginViewModel(config: config)
            model.appeared()
            recorder.ready?(true)
            switch scenario {
            case 0: recorder.result?(.otherPhone)
            case 1: recorder.result?(.cancelled)
            case 2: config.service.invalidateAttempt()
            case 3: permitted.value = false
            case 4: config.service.displayedLegal = { [changed] in changed }
            case 5: recorder.onDismiss = { [weak config] in config?.carrier?.cancel() }
            default: model.disappeared()
            }
            recorder.result?(.authorized(try grant()))
            XCTAssertEqual(recorder.dismissals, 1)
            XCTAssertFalse(model.agreed)
            XCTAssertFalse(model.submitting)
            XCTAssertEqual(model.step, .phone)
            XCTAssertNil(config.service.lastCommit)
        }
    }

    func testWithdrawAfterAuthorizationBeforeSubmissionDoesNotConsumeGrant() async throws {
        let recorder = CarrierRecorder()
        let config = page(recorder)
        let model = LoginViewModel(config: config)
        model.appeared()
        recorder.ready?(true)
        let auth = try grant()
        recorder.result?(.authorized(auth))
        XCTAssertTrue(model.submitting)
        config.carrier?.cancel()
        await waitUntil { !model.submitting }
        XCTAssertNotNil(auth.consume(for: versions))
        XCTAssertNil(config.service.lastCommit)
        XCTAssertFalse(model.agreed)
    }
}
