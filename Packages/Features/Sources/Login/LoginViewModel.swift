import Combine
import DesignSystem
import Foundation

/// 登录页状态与动作（UiState / Action，03 §3.2）。一个路由 Login，两步：手机号 → 验证码。
@MainActor
public final class LoginViewModel: ObservableObject {
    public enum Step: Equatable {
        case phone
        case code
    }

    public static let agreementType = "agreement"
    public static let privacyType = "privacy"

    @Published public var step: Step = .phone
    @Published public internal(set) var phoneText = ""
    @Published public internal(set) var codeText = ""
    @Published public internal(set) var agreed = false
    @Published public internal(set) var sending = false
    @Published public internal(set) var submitting = false
    /// 每次更换号码或退出输入阶段，旧任务就失去修改新表单的资格。
    var smsFormRevision = 0
    /// 每次设成非空（含同一句错误再出一次）都记一次，页面据此播报并把读屏焦点移到错误行（FU-IOS-A11Y-03）。
    @Published public var phoneError = "" {
        didSet {
            if !phoneError.isEmpty {
                phoneErrorCount += 1
            }
        }
    }

    @Published public var codeError = "" {
        didSet {
            if !codeError.isEmpty {
                codeErrorCount += 1
            }
        }
    }

    /// 手机号 / 验证码错误出现的次数（播报与移焦的触发）。
    @Published public private(set) var phoneErrorCount = 0
    @Published public private(set) var codeErrorCount = 0
    @Published public internal(set) var sentTo = ""
    @Published public internal(set) var now: Int64 = 0
    @Published public var dialog: LoginDialog?
    @Published public var toast: CouliToastMessage?
    /// 正在进行的第三方登录（provider；APP-05b）。
    @Published public internal(set) var oauthProvider: String?
    /// 读屏播报（D10-2767：发码限流走完时播一次「可以重新获取」）。`announcementCount` 每播一次加一，页面据此发系统播报。
    @Published public private(set) var announcement = ""
    @Published public private(set) var announcementCount = 0

    public let config: LoginPageConfig
    var agreement: AgreementState
    /// 登录按钮的 42901 禁用截止（共性 11）。发码的倒计时与限流不在这里：一律读 LoginService 按规范化号码记的截止时间
    /// （共性 21）。
    var limits = LoginRateLimits()
    /// 确认框同意后要继续的动作。
    var afterConfirm: (() -> Void)?
    var consentPurpose = LoginConsentPurpose.sendCode
    var returningFromAgreement: String?
    var wasCountingDown = false
    @Published var codeUnavailable = false
    @Published var sendError = ""
    var ticker: Task<Void, Never>?
    /// 上一拍时当前号码是否处于发码 42901 限流期（D10-2767：走完播报一次用）。换号、页面重现、计时启动时按当前状态重置，
    /// 只有同一号码在计时中走完才播报。
    var limitTracked = false
    /// 待绑定码变化（剪贴板确认、邀请链接、【移除】、带码登录）转成本页的变化通知，小字行跟着刷新（APP-17c）。
    private var pendingWatch: AnyCancellable?

    public init(config: LoginPageConfig) {
        self.config = config
        let service = config.service
        agreement = AgreementState(clock: { MainActor.assumeIsolated { service.now } })
        now = service.now
        pendingWatch = service.pendingInvite?.objectWillChange.sink { [weak self] _ in
            MainActor.assumeIsolated { self?.objectWillChange.send() }
        }
    }

    var service: LoginService {
        config.service
    }

    /// 登录页顶部的待绑定码小字行（APP-17c，BR-TEXT-14 `login.pending_invite`）：现读共享容器，读取不消费；受限登录不显示（G20）。
    public var pendingInviteRow: PendingInviteRow? {
        PendingInviteRow.of(service.pendingInvite, restricted: config.restricted)
    }

    /// 小字行的【移除】：丢弃待绑定码（之后的登录不带）。
    public func removePendingInvite(matching expected: String? = nil) {
        guard config.isCurrent(), !config.restricted else { return }
        service.pendingInvite?.remove(matching: expected)
    }

    func text(_ key: String) -> String {
        config.texts.text(key)
    }

    func format(_ key: String, _ name: String, _ value: String) -> String {
        config.texts.format(key, [name: value])
    }

    // MARK: - 计时

    /// 验证码页「N 秒后可重新获取」：当前号码（规范化后）在 LoginService 里的发码截止时间——成功发码的倒计时或 42901 的
    /// 禁用期（共性 21）。换号即换成新号码的截止，换回旧号码时旧限制照样生效。
    public var resendCountdown: Int {
        service.sendRemainingSec(phoneText, now: now)
    }

    /// 当前号码处于发码 42901 限流期（只禁用发码入口，共性 11、21）。
    public var sendRateLimited: Bool {
        service.sendRateLimited(phoneText, now: now)
    }

    /// 普通倒计时精确到秒，较长等待按 BR-TEXT-14 表 C 向上取整。
    public static let waitSecondsShown = 60

    public var loginRateLimited: Bool {
        limits.loginBlocked(now: now)
    }

    public var canSubmit: Bool {
        CodeInput.accept(codeText).complete && !loginRateLimited && !submitting
    }

    func startTicking() {
        now = service.now
        limitTracked = sendRateLimited
        wasCountingDown = step == .code && resendCountdown > 0
        guard ticker == nil else { return }
        ticker = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 1_000_000_000)
                // 离页（disappeared 取消计时）后的这一拍不再刷新、不补播「可以重新获取」
                guard !Task.isCancelled else { return }
                guard let self else { return }
                now = service.now
                noteLimitEnd()
                checkCodeExpiry()
                if !countdownActive {
                    ticker = nil
                    return
                }
            }
        }
    }

    /// 计时每一拍：同一号码的发码 42901 限流期这一拍走完 → 播报一次「可以重新获取」（D10-2767；不逐秒播报）。
    func noteLimitEnd() {
        let limited = sendRateLimited
        let awaitingResend = step == .code && resendCountdown > 0
        if (limitTracked && !limited) || (wasCountingDown && !awaitingResend && step == .code) {
            announce(text(LoginKeys.canResend))
        }
        wasCountingDown = awaitingResend
        limitTracked = limited
    }

    func announce(_ message: String) {
        guard !message.isEmpty else { return }
        announcement = message
        announcementCount += 1
    }

    /// 还有没走完的倒计时（当前号码的发码截止或登录限流）。
    var countdownActive: Bool {
        resendCountdown > 0 || limits.loginBlocked(now: now) || oauthLimitedAny ||
            (step == .code && !codeUnavailable) || canContinueCode
    }

    /// 页面消失（兜底）：停计时、作废本次尝试。确定出栈的同步出口在 RouterLoginHost.watchLoginPage（共性 9）。
    public func disappeared() {
        ticker?.cancel()
        ticker = nil
        cancelSmsWork()
        if config.isCurrent() {
            service.invalidateAttempt()
        }
    }

    private func cancelSmsWork() {
        smsFormRevision &+= 1
        sending = false
        submitting = false
    }

    // MARK: - 输入

    public func setPhone(_ value: String) {
        guard config.isCurrent() else { return }
        let local = PhoneNumber.inputText(value)
        guard local != phoneText else {
            // 自动填充同一号码时刷新倒计时，不作废这个号码正在进行的请求。
            now = service.now
            return
        }
        phoneText = local
        phoneError = ""
        sendError = ""
        // 换号：作废在途发码（旧号的结果不再改页面）。
        cancelSmsWork()
        service.invalidateAttempt()
        // 显示状态切到新号码的截止时间（共性 21）：按当前时钟重算，新号码还在倒计时 / 限流期就让计时走起来。
        now = service.now
        // 换号先按新号码重置「限流中」记号（D10-2767）：换号不算走完，不播报。
        limitTracked = sendRateLimited
        if countdownActive {
            startTicking()
        }
    }

    public func clearPhone() {
        setPhone("")
    }

    public func setCode(_ value: String) {
        let clean = CodeInput.sanitize(value)
        if clean != codeText {
            codeText = clean
            codeError = ""
        }
    }

    // MARK: - 协议

    public func toggleAgreement() {
        if agreement.checked {
            agreement.uncheck()
        } else {
            agreement.check()
        }
        agreed = agreement.checked
    }

    /// 未勾选时弹 LoginAgreeConfirm；同意后记下点击时刻并继续 next。
    func withAgreement(_ purpose: LoginConsentPurpose = .sendCode, then next: @escaping () -> Void) {
        returningFromAgreement = nil
        consentPurpose = purpose
        agreement.tapLogin()
        if agreement.consumeProceed() {
            next()
            return
        }
        afterConfirm = next
        dialog = .agreeConfirm
    }

    public func confirmAgreement() {
        guard dialog == .agreeConfirm, afterConfirm != nil else { return }
        returningFromAgreement = nil
        agreement.confirm(nowMillis: service.now)
        agreed = true
        dialog = nil
        let next = afterConfirm
        afterConfirm = nil
        if agreement.consumeProceed() {
            next?()
        }
    }

    public func cancelAgreement() {
        returningFromAgreement = nil
        agreement.cancel()
        afterConfirm = nil
        dialog = nil
    }

    /// 看协议不能折算为同意。回到本页时重新展示原确认框，仍要用户明确选择。
    public func openAgreementFromConfirm(_ type: String) {
        guard dialog == .agreeConfirm else { return }
        returningFromAgreement = type
        dialog = nil
        config.onAgreement(type)
    }

    // MARK: - 导航

    /// 左上角：验证码步回手机号步（作废本次尝试）；手机号步关闭登录页。
    public func closeOrBack() {
        if step == .code {
            backToPhone()
        } else {
            config.onClose()
        }
    }

    public func backToPhone() {
        guard config.isCurrent() else { return }
        cancelSmsWork()
        service.invalidateAttempt()
        step = .phone
        codeText = ""
        codeError = ""
        sendError = ""
        codeUnavailable = false
    }

    func showToast(_ key: String?, _ trace6: String) {
        let message = format(key ?? LoginKeys.generic, "trace6", trace6)
        if !message.isEmpty {
            toast = CouliToastMessage(message, icon: .warning)
        }
    }

    /// 页面出现（含从协议页等返回）：立即按当前时钟与截止时间重算倒计时与限流状态；还有没走完的就重启计时（共性 20）。
    public func appeared() {
        now = service.now
        if returningFromAgreement != nil, afterConfirm != nil {
            dialog = .agreeConfirm
        }
        checkCodeExpiry()
        // 离开期间走完的限流不补播（D10-2767）。
        limitTracked = sendRateLimited
        if countdownActive {
            startTicking()
        }
        if config.sessionExpired {
            config.sessionExpired = false
            toast = CouliToastMessage(text(LoginKeys.sessionExpired), icon: .info)
        }
    }
}
