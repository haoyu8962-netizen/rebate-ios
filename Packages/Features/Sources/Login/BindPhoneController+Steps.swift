import CouliNetwork
import Foundation

extension BindPhoneController {
    /// 此刻的可见世代（发起异步请求时记下，结果回来时核对）。
    var visibleTicket: Int {
        visibleGen
    }

    var formGenValue: Int {
        formGen
    }

    var codeRevValue: Int {
        codeRev
    }

    /// 此刻可见（存活、可见、栈顶、前台）。
    var visibleNow: Bool {
        permitted(visibleGen)
    }

    /// 发码成功：记下这个号码与真实截止时刻，倒计时走完时播报一次。
    func armDeadline(_ phone: String, _ deadline: Int64) {
        armedEnd = (phone, deadline)
    }

    func restartTickerIfNeeded() {
        restartTicker()
    }

    private var issue: BindSmsDeadlines.Issue? {
        guard let normalizedPhone else { return nil }
        return service.smsIssue(owner, phone: normalizedPhone)
    }

    var deliveryUnknown: Bool {
        unconfirmedTrace != nil || issue?.confirmed == false
    }

    /// 发送对象和送达提示共用一行，读屏播报也使用同一句。重进只恢复送达状态，不重放旧错误编号。
    func deliveryText(to masked: String) -> String {
        let key = deliveryUnknown ? "login.code.delivery_unknown" : LoginKeys.codeSentTo
        return ErrorTrace.message(key: key, traceId: unconfirmedTrace, append: true) { key, _ in
            texts.format(key, ["phone": masked])
        }
    }

    var usableCode: Bool {
        !codeExpired && (!showingCode || issue?.valid(at: service.clock()) == true)
    }

    var needsTicker: Bool {
        resendRemaining > 0 || armedEnd != nil || issue?.valid(at: now) == true
    }

    /// 已发码五分钟内可继续输入。重发按钮只看独立的冷却或 Retry-After。
    var canContinueCode: Bool {
        guard alive, !codeExpired, let normalizedPhone, service.hasReceivedCode(owner, phone: normalizedPhone)
        else { return false }
        return !sending && !submitting && !pendingBusy && pending == nil
    }

    /// 同一服务的其他页面可能在发码。只同步原号码的在途状态和有效期，不接管其导航、焦点或播报。
    func syncSms(owner target: BindPhoneOwner, phone: String) {
        guard alive, target == owner, normalizedPhone == phone, service.isCurrent(owner) else { return }
        now = service.clock()
        sending = service.smsSending(owner, phone: phone)
        if !sending, let issue, issue.valid(at: now), issue.id != displayedIssue {
            codeExpired = false
            if showingCode {
                resetEntry(for: issue)
            }
        }
        restartTicker()
    }

    /// 真实发码时刻决定到期时间。回前台、重进和慢回包都不重新起算。
    func checkExpiry() {
        guard alive, !sending, !submitting, showingCode, displayedIssue != nil,
              dialog == nil, service.isCurrent(owner) else { return }
        // 核销时服务会立即移除本轮记录。回到前台只根据当前状态更新输入框，不补弹旧弹窗。
        guard let issue else {
            guard visibleNow, !codeExpired || codeError == nil else { return }
            codeExpired = true
            code = ""
            codeError = text("error.20003")
            return
        }
        guard !codeExpired, !issue.valid(at: now) else { return }
        codeExpired = true
        code = ""
        codeError = text("error.20003")
    }

    private func resetEntry(for issue: BindSmsDeadlines.Issue) {
        displayedIssue = issue.id
        unconfirmedTrace = issue.confirmed ? nil : ""
        formGen += 1
        code = ""
        codeError = nil
        codeExpired = false
        fieldEvent = nil
        notice = nil
    }

    /// 凭原页面许可进入验证码步。迟到的成功仍废弃旧数字，但不移焦点或补播。
    func codeSent(_ normalized: String, announce: Bool, trace6: String? = nil) {
        guard let issue else { return }
        resetEntry(for: issue)
        if issue.confirmed, let deadline = service.smsDeadline(owner, phone: normalized) {
            armDeadline(normalized, deadline)
        }
        guard announce, issue.valid(at: now) else { return }
        unconfirmedTrace = trace6
        showingCode = true
        focusCodeRequest += 1
        hooks.announce(deliveryText(to: PhoneNumber.masked(normalized)))
    }

    func editPhone() {
        guard visibleNow, service.isCurrent(owner), !submitting, dialog == nil, pending == nil else { return }
        formGen += 1
        showingCode = false
        displayedIssue = nil
        unconfirmedTrace = nil
        code = ""
        codeError = nil
        fieldEvent = nil
        notice = nil
    }

    func continueCode() {
        guard visibleNow, service.isCurrent(owner), dialog == nil, canContinueCode, let issue else { return }
        resetEntry(for: issue)
        showingCode = true
        focusCodeRequest += 1
    }
}
