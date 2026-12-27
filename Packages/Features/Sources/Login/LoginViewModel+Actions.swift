import DesignSystem
import Foundation

/// 登录页的发码与登录动作。
extension LoginViewModel {
    // MARK: - 发码

    /// 【获取验证码】/【重新获取】。
    public func requestCode() {
        guard acceptingInput, !sending, !submitting, dialog == nil, oauthProvider == nil else { return }
        now = service.now
        let phone = PhoneNumber.normalize(phoneText)
        guard phone.normalized != nil else {
            phoneError = text("error.20001.phone_invalid")
            return
        }
        phoneError = ""
        let remaining = service.resendRemainingSec(phoneText)
        if step == .phone, service.hasReceivedCode(phoneText), remaining > 0 || sendRateLimited {
            // 共性 5：这个号码成功发码的倒计时还没到（例如从验证码页返回、号码没改）：不再发码，回验证码步继续输入已收到的码。
            // 共性 12：发码处于限流期，但这个号码在有效期内收到过码：照样进验证码步，只是不能再发码。
            continueCode()
            return
        }
        guard !sendRateLimited, remaining == 0 else { return }
        withAgreement { [weak self] in
            self?.sendCode()
        }
    }

    /// 进验证码步。倒计时读 LoginService 里这个号码的截止时间（共性 21），这里只启动计时。
    func enterCodeStep(_ normalized: String) {
        resendNeeded = false
        sentTo = PhoneNumber.masked(normalized)
        codeText = ""
        codeError = ""
        step = .code
        startTicking()
    }

    func sendCode() {
        guard !sending, acceptingInput, agreed else { return }
        let generation = inputGeneration
        let phone = phoneText
        let owner = service.attemptOwner
        pendingAuthorization = owner
        sending = true
        Task { @MainActor [weak self] in
            guard let self, generation == inputGeneration, pendingAuthorization === owner else { return }
            guard owner.isValid, acceptingInput, agreed else {
                pendingAuthorization = nil
                sending = false
                return
            }
            let outcome = await service.sendCode(phone)
            guard generation == inputGeneration, pendingAuthorization === owner else { return }
            pendingAuthorization = nil
            sending = false
            if owner.isValid {
                handleSend(outcome)
            }
        }
    }

    func handleSend(_ outcome: SendCodeOutcome) {
        switch outcome.stateRaw {
        case SmsCountdown.stateSent, SendCodeOutcome.countdownActive:
            guard outcome.hasReceivedCode else { return }
            resendNeeded = false
            if step == .code {
                codeText = ""
                codeError = ""
                startTicking()
            } else {
                enterCodeStep(outcome.phone ?? "")
            }
        case SmsCountdown.stateRateLimited:
            showSendLimit(outcome)
        case "risk_blocked":
            dialog = .blockedSending(outcome.textKey ?? "error.44001")
        case "network_error":
            showToast(LoginKeys.networkRetry, "")
        case LoginOutcome.stale, LoginOutcome.busy:
            break
        default:
            showToastOrFieldError(outcome)
            resumePossibleDelivery(outcome)
        }
    }

    /// 共性 16：结果不确定（50401）时号码已记为「可能收到」，照样让用户输入实际收到的码。
    private func resumePossibleDelivery(_ outcome: SendCodeOutcome) {
        guard outcome.hasReceivedCode, let phone = outcome.phone else { return }
        if step == .phone {
            enterCodeStep(phone)
        } else if resendNeeded {
            resendNeeded = false
            codeError = ""
        }
    }

    private func showSendLimit(_ outcome: SendCodeOutcome) {
        // 共性 11：只禁用发码入口；有效的验证码仍可提交。禁用截止已由 LoginService 按号码记下（共性 21）。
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
        guard let normalized = PhoneNumber.normalize(phoneText).normalized, canContinueCode,
              acceptingInput, dialog == nil, !sending, !submitting, oauthProvider == nil else { return }
        // 重新进登录页时只复用短信的有效期。先在手机号页取得本次同意，不沿用上次页面的同意。
        withAgreement { [weak self] in
            guard let self, PhoneNumber.normalize(phoneText).normalized == normalized, canContinueCode else { return }
            enterCodeStep(normalized)
        }
    }

    // MARK: - 登录

    func login() {
        guard canSubmit, let consent = agreement.consentAtMillis else { return }
        submitting = true
        let owner = service.attemptOwner
        let generation = inputGeneration
        let phone = phoneText
        let code = codeText
        let restricted = config.restricted
        Task { @MainActor [weak self] in
            guard let self, generation == inputGeneration else { return }
            guard owner.isValid, acceptingInput, step == .code, agreed else {
                submitting = false
                return
            }
            let outcome = await service.login(
                phone: phone, code: code, consentAtMillis: consent, invite: "", restricted: restricted
            )
            guard generation == inputGeneration else { return }
            submitting = false
            // G12 / G23。旧码的校验错误只作用于当时提交的值，不能替新输入报错，也不补交。
            if codeText != code, ["code_error", "code_expired"].contains(outcome.stateRaw) {
                return
            }
            handleLogin(outcome)
        }
    }

    func handleLogin(_ outcome: LoginOutcome) {
        // G25。服务端限流未校验这串码，保留格子。计时恢复也须等用户再次编辑。
        if outcome.stateRaw != SmsCountdown.stateRateLimited {
            codeText = ""
        }
        switch outcome.stateRaw {
        case LoginOutcome.loggedIn:
            ticker?.cancel()
            ticker = nil
            config.onLoggedIn(outcome)
        case LoginOutcome.stale, LoginOutcome.busy, LoginOutcome.agreementRequired, LoginOutcome.codeIncomplete:
            break
        case "code_error", "code_expired", "field_error":
            handleFieldError(outcome)
        case SmsCountdown.stateRateLimited:
            // 共性 11：登录收到 42901 只阻止提交，不影响重发。
            limits.limitLogin(now: service.now, millis: outcome.disableMillis)
            startTicking()
            showToast(outcome.textKey, outcome.trace6)
        case "registration_blocked":
            // LoginCodeBlocked：不建号，手机号保留，验证码清空需重新获取（BR-ID-05、BR-TEXT-14 login.risk_blocked.desc）。
            requireNewCode()
            dialog = .blocked(outcome.textKey ?? "error.44001")
        case "deletion_processing":
            dialog = .deletionProcessing
        case "network_error":
            showToast(LoginKeys.networkRetry, "")
        case "force_update":
            // 10405：网络层已进强更状态；App 提示先更新，关闭登录页回到强更页。
            ticker?.cancel()
            ticker = nil
            config.onForceUpdate(outcome.textKey)
        default:
            showToast(outcome.textKey, outcome.trace6)
        }
    }

    func requireNewCode() {
        codeText = ""
        codeError = ""
        resendNeeded = true
        if let phone = PhoneNumber.normalize(phoneText).normalized {
            service.deadlines.forgetCode(phone)
        }
    }

    /// 验证码错误 / 失效、字段错误：在对应字段旁提示。
    func handleFieldError(_ outcome: LoginOutcome) {
        switch (outcome.stateRaw, outcome.field) {
        case ("code_error", _):
            codeError = text(outcome.textKey ?? "error.20002")
        case ("code_expired", _):
            requireNewCode()
            codeError = text(outcome.textKey ?? "error.20003")
        case (_, "phone"):
            backToPhone()
            phoneError = text(outcome.textKey ?? "error.20001")
        case (_, "code"):
            codeError = text(outcome.textKey ?? "error.20001")
        default:
            showToast(outcome.textKey, outcome.trace6)
        }
    }
}
