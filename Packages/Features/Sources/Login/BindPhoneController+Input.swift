import Foundation

public extension BindPhoneController {
    // MARK: - 输入

    internal var normalizedPhone: String? {
        PhoneNumber.normalize(phone).normalized
    }

    func setPhone(_ value: String) {
        guard alive, value != phone else { return }
        if PhoneNumber.normalize(value).normalized != normalizedPhone {
            enteringCode = false
            code = ""
            codeError = nil
        }
        phone = value
        phoneError = nil
        formGen += 1
        // 换号：旧号码的并号凭据随弹窗作废（R1-05）
        if case .merge = dialog {
            dialog = nil
        }
        // 换号：旧号码的倒计时结束不播报（共性第 17 条）；新号码按自己的截止时间显示
        if let armed = armedEnd, armed.phone != normalizedPhone {
            armedEnd = nil
        }
        now = service.clock()
        restartTicker()
    }

    func clearPhone() {
        setPhone("")
    }

    func setCode(_ value: String) {
        guard alive else { return }
        let clean = CodeInput.sanitize(value)
        guard clean != code else { return }
        code = clean
        codeError = nil
    }

    // MARK: - 显示

    /// 当前号码距可以再发码还有几秒（倒计时或 42901）。
    var resendRemaining: Int {
        guard let phone = normalizedPhone else { return 0 }
        return service.smsRemainingSec(owner, phone: phone, now: now)
    }

    var canSendCode: Bool {
        alive && !sending && resendRemaining == 0 && pending == nil && dialog == nil
    }

    /// 【绑定】可点：号码合法、6 位码齐全、没有待确认、不在 phoneGate 禁用期、不在提交中。
    var canSubmit: Bool {
        alive && normalizedPhone != nil && CodeInput.accept(code)
            .complete && !submitting && pending == nil && dialog == nil
            && !pendingUnreadable && !service.writeGated(owner)
    }

    /// 待确认卡的【确认上一次提交】/【放弃上一次提交】可点：不在处理中、不在 phoneGate 禁用期（R1-03，与【绑定】同一禁用状态）。
    var pendingActionsEnabled: Bool {
        alive && !pendingBusy && !service.writeGated(owner)
    }

    var inputsLocked: Bool {
        pending != nil
    }
}

// APP-17 只在当前页面接到发码成功后推进。返回保留倒计时，不把验证码带给别的号码。
extension BindPhoneController {
    var canReopenCode: Bool {
        guard let phone = normalizedPhone, resendRemaining > 0 else { return false }
        return !service.smsRateLimited(owner, phone: phone, now: now)
    }

    var canAdvance: Bool {
        alive && normalizedPhone != nil && !sending && !submitting && !pendingBusy
            && !pendingUnreadable && pending == nil && dialog == nil && !writeGated
            && (canSendCode || canReopenCode)
    }

    func advanceFromPhone() {
        guard visibleNow, !enteringCode, canAdvance, let phone = normalizedPhone,
              service.isCurrent(owner) else { return }
        notice = nil
        phoneError = nil
        if canReopenCode {
            enterCodeStep(phone)
        } else {
            sendCode()
        }
    }

    func enterCodeStep(_ phone: String) {
        guard visibleNow, normalizedPhone == phone, service.isCurrent(owner), pending == nil,
              dialog == nil else { return }
        enteringCode = true
        code = ""
        codeError = nil
        phoneError = nil
        notice = nil
    }

    func returnToPhone() {
        guard enteringCode else { return }
        // 作废正在重发的界面回调，已生效的倒计时仍按号码更新。
        formGen += 1
        enteringCode = false
        code = ""
        codeError = nil
        notice = nil
    }

    var acceptsDigits: Bool {
        alive && enteringCode && !sending && !submitting && pending == nil && !pendingBusy
            && !pendingUnreadable && dialog == nil && !writeGated
    }

    func inputCode(_ raw: String) {
        guard visibleNow, acceptsDigits, service.isCurrent(owner) else { return }
        let revision = codeRevValue
        setCode(raw)
        guard codeRevValue != revision else { return }
        notice = nil
        if canSubmit {
            submit()
        }
    }

    func resend() {
        guard visibleNow, acceptsDigits, canSendCode, service.isCurrent(owner) else { return }
        notice = nil
        sendCode()
    }

    func helpWithSMS() {
        guard visibleNow, enteringCode, !submitting, dialog == nil, service.isCurrent(owner) else { return }
        hooks.smsHelp(entryId)
    }
}
