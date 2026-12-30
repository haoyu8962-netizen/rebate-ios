import DesignSystem
import Foundation

/// 登录页的发码与登录动作。
extension LoginViewModel {
    // MARK: - 发码

    /// 【获取验证码】/【重新获取】。
    public func requestCode() {
        guard config.isCurrent(), !sending, !submitting, oauthProvider == nil else { return }
        let phone = PhoneNumber.normalize(phoneText)
        guard let normalized = phone.normalized else {
            phoneError = text("error.20001.phone_invalid")
            return
        }
        phoneError = ""
        let remaining = service.resendRemainingSec(phoneText)
        if step == .phone, service.hasReceivedCode(phoneText), remaining > 0 || sendRateLimited {
            // 共性 5：这个号码成功发码的倒计时还没到（例如从验证码页返回、号码没改）：不再发码，回验证码步继续输入已收到的码。
            // 共性 12：发码处于限流期，但这个号码在有效期内收到过码：照样进验证码步，只是不能再发码。
            withAgreement(.signIn) { [weak self] in self?.enterCodeStep(normalized) }
            return
        }
        // 旧码已失效时，剩余的发码冷却时间不能被当成仍有可用验证码。
        guard !sendRateLimited, remaining == 0 else { return }
        withAgreement { [weak self] in
            self?.sendCode()
        }
    }

    /// 进验证码步。倒计时读 LoginService 里这个号码的截止时间（共性 21），这里只启动计时。
    func enterCodeStep(_ normalized: String) {
        sentTo = PhoneNumber.masked(normalized)
        sendError = ""
        codeText = ""
        codeError = ""
        codeUnavailable = false
        step = .code
        startTicking()
    }

    func sendCode() {
        guard config.isCurrent(), !sending else { return }
        sendError = ""
        sending = true
        let requested = phoneText
        let revision = smsFormRevision
        Task { @MainActor [weak self] in
            guard let self, smsFormRevision == revision else { return }
            defer {
                if smsFormRevision == revision {
                    sending = false
                }
            }
            guard config.isCurrent(), phoneText == requested else { return }
            let outcome = await service.sendCode(requested)
            guard config.isCurrent(), smsFormRevision == revision, phoneText == requested else { return }
            handleSend(outcome)
        }
    }

    func handleSend(_ outcome: SendCodeOutcome) {
        switch outcome.stateRaw {
        case SmsCountdown.stateSent, SendCodeOutcome.countdownActive:
            guard outcome.hasReceivedCode else { return }
            if step == .code {
                codeError = ""
                codeText = ""
                codeUnavailable = false
                startTicking()
            } else {
                enterCodeStep(outcome.phone ?? "")
            }
        case SmsCountdown.stateRateLimited:
            handleSendRateLimit(outcome)
        case LoginOutcome.stale, LoginOutcome.busy:
            break
        case "risk_blocked":
            dialog = .sendBlocked(outcome.textKey ?? "error.44001")
        default:
            showToastOrFieldError(outcome)
            if outcome.providerTimedOut, let phone = outcome.phone {
                enterCodeStep(phone)
            }
        }
    }

    private func handleSendRateLimit(_ outcome: SendCodeOutcome) {
        // 共性 11：只禁用发码入口；登录按钮照常（仍有效的验证码可以提交）。禁用截止已由 LoginService 按号码记下（共性 21）。
        startTicking()
        if step == .phone, outcome.hasReceivedCode, let phone = outcome.phone {
            enterCodeStep(phone)
        }
        if step == .phone {
            // D10-2773：留在手机号步时不弹轻提示，改由框下常驻说明（login.rateLimitNotice）承担；只在真正收到 42901 的
            // 这一下播报一次常驻说明文字（关页重进、换回仍在限流的号码时不播），不移焦。
            if sendRateLimited {
                announce(text(LoginKeys.rateLimited))
            }
        } else {
            // 验证码步（含有效期内收到过码、从手机号步直接进来的）照旧轻提示。
            showToast(outcome.textKey, outcome.trace6)
        }
    }

    private func showToastOrFieldError(_ outcome: SendCodeOutcome) {
        guard outcome.field == "phone" else {
            if outcome.stateRaw == "network_error" {
                sendError = text("login.network_retry")
            } else if outcome.stateRaw == "service_error" {
                sendError = format(outcome.textKey ?? LoginKeys.generic, "trace6", outcome.trace6)
            }
            showToast(outcome.textKey, outcome.trace6)
            return
        }
        phoneError = text(outcome.textKey ?? "error.20001")
        if step == .code {
            showToast(outcome.textKey, outcome.trace6)
        }
    }

    /// 「继续输入验证码」（共性 16）：独立入口，不以能否重发为条件；这个号码在有效期内收到过（或可能收到过）验证码时出现。
    public var canContinueCode: Bool {
        step == .phone && service.hasReceivedCode(phoneText)
    }

    public func continueCode() {
        guard config.isCurrent(), !sending, !submitting, oauthProvider == nil else { return }
        guard let normalized = PhoneNumber.normalize(phoneText).normalized, canContinueCode else { return }
        withAgreement(.signIn) { [weak self] in self?.enterCodeStep(normalized) }
    }

    // MARK: - 登录

    public func submit() {
        guard config.isCurrent(), canSubmit, !codeUnavailable, !sending else { return }
        withAgreement(.signIn) { [weak self] in
            self?.login()
        }
    }

    func login() {
        submitting = true
        let restricted = config.restricted
        let revision = smsFormRevision
        Task { @MainActor [weak self] in
            guard let self, smsFormRevision == revision else { return }
            guard config.isCurrent(), step == .code else {
                submitting = false
                return
            }
            let outcome = await service.login(
                phone: phoneText, code: codeText, consentAtMillis: agreement.consentAtMillis,
                invite: "", restricted: restricted
            )
            guard smsFormRevision == revision || outcome.stateRaw == LoginOutcome.loggedIn else { return }
            submitting = false
            handleLogin(outcome)
        }
    }

    func handleLogin(_ outcome: LoginOutcome) {
        switch outcome.stateRaw {
        case LoginOutcome.loggedIn:
            ticker?.cancel()
            ticker = nil
            config.onLoggedIn(outcome)
        case LoginOutcome.stale, LoginOutcome.busy, LoginOutcome.agreementRequired, LoginOutcome.codeIncomplete:
            break
        case "code_error", "code_expired", "field_error":
            handleFieldError(outcome)
        case "network_error":
            codeText = ""
            codeError = text("login.network_retry")
        case "service_error":
            codeText = ""
            codeError = format(outcome.textKey ?? LoginKeys.generic, "trace6", outcome.trace6)
        case SmsCountdown.stateRateLimited:
            // 共性 11：登录收到 42901 只禁用登录按钮。
            limits.limitLogin(now: service.now, millis: outcome.disableMillis)
            startTicking()
            showToast(outcome.textKey, outcome.trace6)
        case "registration_blocked":
            // LoginCodeBlocked：不建号，手机号保留，验证码清空需重新获取（BR-ID-05、BR-TEXT-14 login.risk_blocked.desc）。
            expireCode(LoginKeys.codeNeeded)
            dialog = .blocked(outcome.textKey ?? "error.44001")
        case "deletion_processing":
            dialog = .deletionProcessing
        case "force_update":
            // 10405：网络层已进强更状态；App 提示先更新，关闭登录页回到强更页。
            ticker?.cancel()
            ticker = nil
            config.onForceUpdate(outcome.textKey)
        default:
            showToast(outcome.textKey, outcome.trace6)
        }
    }

    /// 验证码错误 / 失效、字段错误：在对应字段旁提示。
    func handleFieldError(_ outcome: LoginOutcome) {
        switch (outcome.stateRaw, outcome.field) {
        case ("code_error", _):
            codeText = ""
            codeError = text(outcome.textKey ?? "error.20002")
        case ("code_expired", _):
            expireCode(outcome.textKey ?? "error.20003")
        case (_, "phone"):
            backToPhone()
            phoneError = text(outcome.textKey ?? "error.20001")
        case (_, "code"):
            codeText = ""
            codeError = text(outcome.textKey ?? "error.20001")
        default:
            showToast(outcome.textKey, outcome.trace6)
        }
    }
}
