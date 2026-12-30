import CouliNetwork
import Foundation

/// 发码结果（页面按自己的表单身份决定是否显示）。
public enum BindSmsResult: Equatable, Sendable {
    case sent
    /// BR-ID-05：服务端生成了新码，供应商超时，送达情况未知。
    case deliveryUnknown(trace6: String)
    case rateLimited
    case field(field: String, textKey: String)
    case risk(titleKey: String)
    case navigate(route: String)
    case notice(textKey: String, trace6: String)
    case silent
}

/// 首次绑定和换号共用 purpose=bind。仅在内存保留同一会话各规范化号码的发码时间与结论，不保存验证码。
struct BindSmsDeadlines {
    struct Issue {
        let id = UUID()
        let sentAt: Int64
        let confirmed: Bool

        func valid(at now: Int64) -> Bool {
            now >= sentAt && now - sentAt < Int64(CodeInput.validSeconds) * 1000
        }
    }

    private(set) var owner: BindPhoneOwner?
    private(set) var deadlines = SmsSendDeadlines()
    private(set) var issues: [String: Issue] = [:]
    private(set) var sending: [String: UUID] = [:]
    private var submitted: [String: String] = [:]

    mutating func prepare(_ owner: BindPhoneOwner) {
        guard self.owner != owner else { return }
        self = BindSmsDeadlines()
        self.owner = owner
    }

    mutating func acquire(_ phone: String) -> UUID? {
        guard sending[phone] == nil else { return nil }
        let ticket = UUID()
        sending[phone] = ticket
        return ticket
    }

    mutating func finish(_ phone: String, ticket: UUID) -> Bool {
        guard sending[phone] == ticket else { return false }
        sending[phone] = nil
        return true
    }

    mutating func record(_ phone: String, until: Int64, kind: String) {
        deadlines.record(phone, until: until, kind: kind)
    }

    mutating func recordSent(_ phone: String, at sentAt: Int64, confirmed: Bool) {
        submitted[phone] = nil
        issues[phone] = Issue(sentAt: sentAt, confirmed: confirmed)
    }

    /// 确认、放弃也可能返回原键的 30411。只核销当时提交的那一轮，新发的码不属于旧键。
    mutating func submitting(_ key: String, phone: String) {
        guard issues[phone] != nil else { return }
        submitted[phone] = key
    }

    mutating func invalidate(_ phone: String) {
        submitted[phone] = nil
        issues[phone] = nil
    }

    mutating func invalidateSubmitted(_ key: String) {
        if let phone = submitted.first(where: { $0.value == key })?.key {
            invalidate(phone)
        }
    }

    /// 绑定成功后，之前在途的短信回包也不能恢复输入资格。重发冷却单独保留。
    mutating func bound() {
        sending.removeAll()
        issues.removeAll()
        submitted.removeAll()
    }
}

public extension BindPhoneService {
    func smsRemainingSec(_ owner: BindPhoneOwner, phone: String, now: Int64) -> Int {
        guard sms.owner == owner, isCurrent(owner) else { return 0 }
        return sms.deadlines.remainingSec(phone, now: now)
    }

    func smsRateLimited(_ owner: BindPhoneOwner, phone: String, now: Int64) -> Bool {
        guard sms.owner == owner, isCurrent(owner) else { return false }
        return sms.deadlines.active(phone, now: now)?.kind == SmsCountdown.stateRateLimited
    }

    func smsDeadline(_ owner: BindPhoneOwner, phone: String) -> Int64? {
        guard sms.owner == owner, isCurrent(owner) else { return nil }
        return sms.deadlines.until(phone)
    }

    func smsSending(_ owner: BindPhoneOwner, phone: String) -> Bool {
        sms.owner == owner && isCurrent(owner) && sms.sending[phone] != nil
    }

    internal func smsIssue(_ owner: BindPhoneOwner, phone: String) -> BindSmsDeadlines.Issue? {
        guard sms.owner == owner, isCurrent(owner) else { return nil }
        return sms.issues[phone]
    }

    func hasReceivedCode(_ owner: BindPhoneOwner, phone: String) -> Bool {
        smsIssue(owner, phone: phone)?.valid(at: clock()) == true
    }

    func invalidateSmsCode(_ owner: BindPhoneOwner, phone: String) {
        guard sms.owner == owner, isCurrent(owner) else { return }
        sms.invalidate(phone)
    }

    /// 只对仍是同一会话的对应写请求结算，页面离开不影响核销。
    internal func settleSms(_ owner: BindPhoneOwner, key: String, result: ApiResult, kind: BindSettledKind) {
        guard sms.owner == owner, isCurrent(owner) else { return }
        if kind == .done {
            sms.bound()
        } else if case let .failure(code, _, _, _, _, _) = result, code == 20003 || code == 30411 {
            sms.invalidateSubmitted(key)
        }
    }
}
