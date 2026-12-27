import CouliNetwork
@testable import Login
import XCTest

@MainActor
final class RepeatedLoginAgreementTests: XCTestCase {
    private func exercise(_ old: (LoginAgreementActions) -> Void) {
        LoginStubProtocol.install { _ in failReply(50305) }
        let env = OAuthHarness()
        let config = LoginPageConfig(service: env.service, texts: KeyTexts())
        var visited: [String] = []
        config.onAgreement = { visited.append($0) }
        config.oauth = env.oauth
        let model = LoginViewModel(config: config)
        model.setPhone("13800138000")
        model.requestCode()
        XCTAssertEqual(model.dialog, .agreeConfirm)
        let expired = model.agreementActions
        expired.cancel()
        model.requestCode()
        let current = model.agreementActions
        old(expired)
        XCTAssertEqual(model.dialog, .agreeConfirm)
        XCTAssertFalse(model.agreed)
        XCTAssertFalse(model.sending)
        XCTAssertTrue(visited.isEmpty)
        current.open(LoginViewModel.privacyType)
        XCTAssertEqual(visited, [LoginViewModel.privacyType])
        XCTAssertNil(model.dialog)
        current.confirm()
        XCTAssertFalse(model.agreed)
        XCTAssertFalse(model.sending)
        model.disappeared()
    }

    func testEarlierAcceptCannotSend() {
        exercise { $0.confirm() }
    }

    func testEarlierCancelCannotDismiss() {
        exercise { $0.cancel() }
    }

    func testEarlierLinksCannotNavigate() {
        exercise { $0.open(LoginViewModel.agreementType) }
        exercise { $0.open(LoginViewModel.privacyType) }
    }

    func testClosedSMSPromptCannotStartApple() {
        LoginStubProtocol.install { _ in failReply(50305) }
        let env = OAuthHarness()
        let config = LoginPageConfig(service: env.service, texts: KeyTexts())
        config.oauth = env.oauth
        let model = LoginViewModel(config: config)
        model.setPhone("13800138000")
        model.requestCode()
        let first = model.agreementActions
        first.cancel()
        model.startOAuth(OAuthProvider.apple)
        first.confirm()
        XCTAssertEqual(model.dialog, .agreeConfirm)
        XCTAssertFalse(model.agreed)
        XCTAssertNil(model.oauthProvider)
        model.disappeared()
    }
}
