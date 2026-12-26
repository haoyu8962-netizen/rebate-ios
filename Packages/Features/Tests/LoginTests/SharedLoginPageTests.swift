import Foundation
@testable import Login
import XCTest

/// DSX-140。步骤只驱动真实页面入口，网络停在内存中，按向量指定的顺序交付响应。
@MainActor
final class SharedLoginPageTests: XCTestCase {
    typealias Row = [String: Any]

    private func rows(_ group: String) throws -> [Row] {
        var url = URL(fileURLWithPath: #filePath)
        for _ in 0..<5 {
            url.deleteLastPathComponent()
        }
        url.appendPathComponent("contracts/snapshot/specs/client/login-vectors.json")
        let root = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? Row)
        return try XCTUnwrap(root[group] as? [Row])
    }

    func testAgreementConfirmationKeysByAction() throws {
        let cases = try rows("agreementConfirm")
        XCTAssertEqual(cases.count, 4)
        for row in cases {
            let action = try XCTUnwrap(LoginConfirmationAction(rawValue: try XCTUnwrap(row["action"] as? String)))
            let expected = try XCTUnwrap(row["expect"] as? [String: String])
            let actual = ["titleKey": action.titleKey, "bodyKey": action.bodyKey,
                          "primaryKey": action.primaryKey, "secondaryKey": action.secondaryKey]
            for (key, value) in expected {
                XCTAssertEqual(actual[key], value, action.rawValue + " " + key)
            }
        }
    }

    func testAgreementCancelledOnPhoneChangeOrLeaving() {
        LoginStubProtocol.install { _ in failReply(20001) }
        let env = LoginHarness()
        let model = LoginViewModel(config: LoginPageConfig(service: env.service, texts: KeyTexts()))
        model.setPhone("13800138000")
        model.requestCode()
        XCTAssertEqual(model.dialog, .agreeConfirm)
        model.setPhone("13800138001")
        model.confirmAgreement()
        XCTAssertFalse(model.agreed)
        XCTAssertFalse(model.sending)
        model.requestCode()
        XCTAssertEqual(model.dialog, .agreeConfirm)
        model.disappeared()
        model.appeared()
        model.confirmAgreement()
        XCTAssertNil(model.agreement.consentAtMillis)
        XCTAssertFalse(model.agreed)
        XCTAssertFalse(model.sending)
        XCTAssertTrue(LoginStubProtocol.requests(path: Paths.sms).isEmpty)
    }

    func testExpiryBoundaryDoesNotSendAfterFiveMinutes() async {
        LoginStubProtocol.install { request in
            request.path == Paths.sms ? okReply(#"{"resend_after_sec":60,"expires_in_sec":300}"#) : failReply(20002)
        }
        let env = LoginHarness()
        let model = await beginCode(env)
        env.clock.value += 299_999
        model.setCode("111111")
        await waitUntil { !model.submitting }
        XCTAssertEqual(LoginStubProtocol.requests(path: Paths.login).count, 1)
        env.clock.value += 1
        model.setCode("222222")
        XCTAssertFalse(model.submitting)
        XCTAssertTrue(model.resendNeeded)
        XCTAssertTrue(model.codeText.isEmpty)
        XCTAssertEqual(LoginStubProtocol.requests(path: Paths.login).count, 1)
        model.disappeared()
    }

    func testInvalidatedCodeCannotBeReopenedDuringCooldown() async {
        LoginStubProtocol.install { request in
            request.path == Paths.sms ? okReply(#"{"resend_after_sec":60,"expires_in_sec":300}"#) : failReply(20003)
        }
        let env = LoginHarness()
        let model = await beginCode(env)
        model.setCode("111111")
        await waitUntil { !model.submitting }
        XCTAssertTrue(model.resendNeeded)
        model.backToPhone()
        XCTAssertFalse(model.canContinueCode)
        XCTAssertTrue(model.waitingForNewCode)
        model.requestCode()
        model.continueCode()
        XCTAssertEqual(model.step, .phone)
        XCTAssertFalse(model.sending)
        XCTAssertEqual(LoginStubProtocol.requests(path: Paths.sms).count, 1)
        env.advance(seconds: 60)
        model.requestCode()
        await waitUntil { !model.sending }
        XCTAssertEqual(model.step, .code)
        XCTAssertFalse(model.resendNeeded)
        XCTAssertEqual(LoginStubProtocol.requests(path: Paths.sms).count, 2)
        model.disappeared()
    }

    private func beginCode(_ env: LoginHarness) async -> LoginViewModel {
        let model = LoginViewModel(config: LoginPageConfig(service: env.service, texts: KeyTexts()))
        model.setPhone("13800138000")
        model.toggleAgreement()
        model.requestCode()
        await waitUntil { !model.sending }
        XCTAssertEqual(model.step, .code)
        return model
    }

    func testAllCodeAutoSubmitScenarios() async throws {
        let cases = try rows("codeAutoSubmit")
        XCTAssertEqual(cases.count, 14)
        for row in cases {
            let name = try XCTUnwrap(row["name"] as? String)
            let steps = try XCTUnwrap(row["steps"] as? [Row])
            let expected = try XCTUnwrap(row["expect"] as? Row)
            try await run(name, steps, expected)
        }
    }

    private func run(_ name: String, _ steps: [Row], _ expected: Row) async throws {
        LoginStubProtocol.install { request in
            request.path == Paths.sms ? okReply(#"{"resend_after_sec":60,"expires_in_sec":300}"#) : .hold(name)
        }
        let env = LoginHarness()
        let model = LoginViewModel(config: LoginPageConfig(service: env.service, texts: KeyTexts()))
        model.setPhone("13800138000")
        defer {
            model.disappeared()
            if LoginStubProtocol.isHeld(name) {
                LoginStubProtocol.release(name, with: failReply(20002))
            }
        }
        var times: [Int64] = []
        for (index, action) in steps.enumerated() {
            env.advance(seconds: 1)
            times.append(env.clock.value)
            let label = "\(name) #\(index)"
            try await perform(action, model, env, name, label)
            if let step = action["step"] as? String {
                XCTAssertEqual(model.step == .phone ? "phone" : "code", step, label)
            }
            if action["confirm"] != nil {
                let kind = model.dialog == .agreeConfirm ? model.confirmation.rawValue : nil
                XCTAssertEqual(kind, action["confirm"] as? String, label)
            }
        }
        XCTAssertFalse(model.submitting, name)
        XCTAssertEqual(LoginStubProtocol.requests(path: Paths.sms).count, expected["sends"] as? Int, name)
        let actual = LoginStubProtocol.requests(path: Paths.login)
        let requests = try XCTUnwrap(expected["requests"] as? [Row])
        XCTAssertEqual(actual.count, requests.count, name)
        for (sent, request) in zip(actual, requests) {
            let body = bodyObject(try XCTUnwrap(sent.body))
            XCTAssertEqual(body["code"] as? String, request["code"] as? String, name)
            let position = try XCTUnwrap(request["consentAtStep"] as? Int)
            guard times.indices.contains(position) else { return XCTFail(name) }
            XCTAssertEqual(body["consent_at"] as? String, LoginService.isoTime(times[position]), name)
        }
    }

    private func perform(
        _ row: Row, _ model: LoginViewModel, _ env: LoginHarness, _ name: String, _ label: String
    ) async throws {
        let op = try XCTUnwrap(row["op"] as? String, label)
        switch op {
        case "check", "uncheck":
            model.toggleAgreement()
            XCTAssertEqual(model.agreed, op == "check", label)
        case "getCode", "resend": model.requestCode()
        case "continueCode": model.continueCode()
        case "back": model.backToPhone()
        case "confirmAgree", "cancelConfirm":
            let before = model.agreement.consentAtMillis
            if op == "confirmAgree" {
                model.confirmAgreement()
            } else {
                model.cancelAgreement()
            }
            if row["visible"] as? Bool == false {
                XCTAssertEqual(before, model.agreement.consentAtMillis, label)
                XCTAssertEqual(model.agreed, before != nil, label)
            }
        case "advance": env.clock.value += try XCTUnwrap(row["ms"] as? Int64)
        case "field": XCTAssertEqual(model.codeText, row["value"] as? String, label)
        case "input":
            let before = model.submitting
            model.setCode(try XCTUnwrap(row["code"] as? String, label))
            XCTAssertEqual(!before && model.submitting, row["submits"] as? Bool, label)
            if model.submitting {
                await waitUntil { LoginStubProtocol.isHeld(name) }
            }
        case "respond": try await respond(row, name, model, label)
        default: XCTFail("\(label) 未识别动作 \(op)")
        }
        if model.sending {
            await waitUntil { !model.sending }
        }
    }

    private func respond(_ row: Row, _ name: String, _ model: LoginViewModel, _ label: String) async throws {
        guard LoginStubProtocol.isHeld(name) else { return XCTFail(label + " 缺待处理请求") }
        let code = try XCTUnwrap(row["code"] as? Int, label)
        if let current = row["current"] as? Bool {
            let body = try XCTUnwrap(LoginStubProtocol.requests(path: Paths.login).last?.body)
            XCTAssertEqual(bodyObject(body)["code"] as? String == model.codeText, current, label)
        }
        let headers = (row["retryAfter"] as? String).map { ["Retry-After": $0] } ?? [:]
        let reply = code == 0 ? okReply(loginData(scope: "full")) : failReply(code, headers: headers)
        LoginStubProtocol.release(name, with: reply)
        await waitUntil { !model.submitting }
    }
}
