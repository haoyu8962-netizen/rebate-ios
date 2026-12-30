import Foundation

enum LoginConsentPurpose {
    case sendCode
    case signIn
    case provider

    var titleKey: String {
        self == .sendCode ? LoginKeys.confirmOK : LoginKeys.confirmLogin
    }

    var bodyKey: String {
        self == .provider ? LoginKeys.confirmOAuthBody : LoginKeys.confirmBody
    }
}

extension LoginViewModel {
    var deliveryText: String {
        let phone = PhoneNumber.normalize(phoneText).normalized
        let unknown = phone.map { service.deadlines.unconfirmed.contains($0) } ?? false
        return format(unknown ? "login.code.delivery_unknown" : LoginKeys.codeSentTo, "phone", sentTo)
    }

    var waitingToSend: Bool {
        sendRateLimited || (resendCountdown > 0 && !canContinueCode)
    }

    /// 冷却时继续用已发的码。限流时保留发码禁用原因，仍有效的码可从独立入口输入。
    var resumeIsPrimary: Bool {
        canContinueCode && resendCountdown > 0 && !sendRateLimited
    }

    var canRequestCode: Bool {
        PhoneNumber.normalize(phoneText).valid && !waitingToSend && !sending && !submitting && oauthProvider == nil
    }

    func validatePhoneOnBlur() {
        guard step == .phone, !phoneText.isEmpty, phoneError.isEmpty,
              !PhoneNumber.normalize(phoneText).valid else { return }
        phoneError = text("error.20001.phone_invalid")
    }

    /// 只在用户输入的最后一位触发。切回前台、视图重建、网络恢复均不重放登录。
    func editCode(_ value: String) {
        guard step == .code, !sending, !submitting, dialog == nil, !loginRateLimited else { return }
        checkCodeExpiry()
        guard !codeUnavailable else { return }
        guard let entered = CodeInput.edited(value) else {
            codeText = ""
            codeError = text(LoginKeys.codeFormat)
            return
        }
        guard entered != codeText else { return }
        setCode(entered)
        if canSubmit {
            submit()
        }
    }

    func checkCodeExpiry() {
        guard step == .code, !submitting, !sending, !codeUnavailable,
              !service.hasReceivedCode(phoneText) else { return }
        expireCode("error.20003")
    }

    func expireCode(_ key: String) {
        if let phone = PhoneNumber.normalize(phoneText).normalized {
            service.deadlines.invalidateCode(for: phone)
        }
        codeText = ""
        codeUnavailable = true
        codeError = text(key)
    }
}

extension CodeInput {
    /// 完整替换在输入控件中按编辑范围处理。这里永远不截取超长的候选验证码。
    static func edited(_ raw: String) -> String? {
        let clean = raw.precomposedStringWithCompatibilityMapping.filter { !$0.isWhitespace && $0 != "-" }
        return clean.count <= length && accept(clean).digitsOnly ? clean : nil
    }
}
