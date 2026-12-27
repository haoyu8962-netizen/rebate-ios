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
    @Published public private(set) var inviteReward: String?
    @Published public internal(set) var resendNeeded = false
    @Published public private(set) var confirmation: LoginConfirmationAction = .getCode
    /// 键盘自动填入后到异步任务真正开始前也可能已返回或离页。
    var inputGeneration = 0
    // 路由出栈比 SwiftUI 的 onDisappear 早。旧页既不能再借用新尝试，也不能在清理时取消新页。
    private var pageOwner: AttemptOwner
    private var presented = true
    var acceptingInput: Bool {
        presented && pageOwner.isValid
    }

    @Published public internal(set) var agreed = false
    @Published public internal(set) var sending = false
    @Published public internal(set) var submitting = false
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
    @Published public var dialog: LoginDialog? {
        didSet { dialogID += 1 }
    }

    private(set) var dialogID = 0
    @Published public var toast: CouliToastMessage?
    /// 正在进行的第三方登录（provider；APP-05b）。
    @Published public internal(set) var oauthProvider: String?
    /// 点击后到发码或授权结束前的本次尝试。取消勾选只能中止这一份。
    var pendingAuthorization: AttemptOwner?
    /// 读屏播报（D10-2767：发码限流走完时播一次「可以重新获取」）。`announcementCount` 每播一次加一，页面据此发系统播报。
    @Published public private(set) var announcement = ""
    @Published public private(set) var announcementCount = 0

    public let config: LoginPageConfig
    var agreement: AgreementState
    /// 登录按钮的 42901 禁用截止（共性 11）。发码的倒计时与限流不在这里：一律读 LoginService 按规范化号码记的截止时间
    /// （共性 21）。
    var limits = LoginRateLimits()
    /// 确认框同意后要继续的动作。
    private var afterConfirm: (owner: AttemptOwner, action: () -> Void)?
    var ticker: Task<Void, Never>?
    /// 上一拍时当前号码是否处于发码 42901 限流期（D10-2767：走完播报一次用）。换号、页面重现、计时启动时按当前状态重置，
    /// 只有同一号码在计时中走完才播报。
    var limitTracked = false
    /// 待绑定码变化（剪贴板确认、邀请链接、【移除】、带码登录）转成本页的变化通知，小字行跟着刷新（APP-17c）。
    private var pendingWatch: AnyCancellable?

    public init(config: LoginPageConfig) {
        self.config = config
        let service = config.service
        pageOwner = service.attemptOwner
        agreement = AgreementState(clock: { MainActor.assumeIsolated { service.now } })
        now = service.now
        if !config.restricted {
            config.inviteRewards?.assign(to: &$inviteReward)
        }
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
    public func removePendingInvite() {
        service.pendingInvite?.remove()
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

    /// 发码等待按秒显示的上限（D10-2767）：剩余不超过这个秒数用「{n} 秒后可重新获取」；42901 限流剩余更长时显示
    /// 「操作太频繁」既有文案（契约补按分钟 / 小时的键之前）。
    public static let waitSecondsShown = 60

    /// 旧码在发码冷却结束前就失效时，手机号页显示剩余秒数，不让用户继续用失效码。
    var waitingForNewCode: Bool {
        sendRateLimited || (resendCountdown > 0 && !service.hasReceivedCode(phoneText))
    }

    public var loginRateLimited: Bool {
        limits.loginBlocked(now: now)
    }

    public var canSubmit: Bool {
        step == .code && acceptingInput && agreed && agreement.consentAtMillis != nil && dialog == nil
            && !resendNeeded && !submitting && !sending && !loginRateLimited && CodeInput.accept(codeText).complete
    }

    func startTicking() {
        now = service.now
        limitTracked = sendRateLimited
        guard ticker == nil else { return }
        ticker = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 1_000_000_000)
                // 离页（disappeared 取消计时）后的这一拍不再刷新、不补播「可以重新获取」
                guard !Task.isCancelled else { return }
                guard let self else { return }
                now = service.now
                noteLimitEnd()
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
        if limitTracked, !limited {
            announce(text(LoginKeys.canResend))
        }
        limitTracked = limited
    }

    func announce(_ message: String) {
        guard !message.isEmpty else { return }
        announcement = message
        announcementCount += 1
    }

    /// 还有没走完的倒计时（当前号码的发码截止或登录限流）。
    var countdownActive: Bool {
        resendCountdown > 0 || limits.loginBlocked(now: now) || oauthLimitedAny
    }

    /// 页面消失（兜底）：停计时、作废本次尝试。确定出栈的同步出口在 RouterLoginHost.watchLoginPage（共性 9）。
    public func disappeared() {
        dialogID += 1
        presented = false
        invalidateInput()
        ticker?.cancel()
        ticker = nil
        if pageOwner.isValid {
            service.invalidateAttempt()
        }
    }

    /// 页面内换号、返回或取消时，只有当前页面能作废旧操作并继续响应下一次点击。
    private func renewAttempt() {
        guard acceptingInput else { return }
        service.invalidateAttempt()
        pageOwner = service.attemptOwner
    }

    // MARK: - 输入

    public func setPhone(_ value: String) {
        guard acceptingInput, value != phoneText else { return }
        invalidateInput()
        resendNeeded = false
        phoneText = value
        phoneError = ""
        // 换号：作废在途发码（旧号的结果不再改页面）。
        renewAttempt()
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

    /// 短信自动填充、整段粘贴和逐位输入用同一入口。只因用户这次输入刚好输满而提交，不在计时恢复时重放。
    public func setCode(_ value: String) {
        guard acceptingInput, step == .code, agreed, dialog == nil, !sending, !resendNeeded else { return }
        now = service.now
        if loginRateLimited {
            showToast(LoginKeys.rateLimited, "")
            return
        }
        if !submitting, !service.hasReceivedCode(phoneText) {
            requireNewCode()
            return
        }
        let clean = CodeInput.sanitize(value)
        guard clean != codeText else { return }
        codeText = clean
        codeError = ""
        if canSubmit {
            login()
        }
    }

    func invalidateInput() {
        cancelAgreement()
        inputGeneration += 1
        pendingAuthorization = nil
        oauthProvider = nil
        codeText = ""
        submitting = false
        sending = false
    }
}

// MARK: - 协议与导航

public extension LoginViewModel {
    func toggleAgreement() {
        guard acceptingInput, step == .phone, dialog == nil else { return }
        config.carrier?.cancel()
        if agreement.checked {
            agreement.uncheck()
            // 重新勾选需要重新点登录。已受理短信的有效期与倒计时仍归 LoginService 管理。
            if let owner = pendingAuthorization {
                invalidateInput()
                if owner.isValid {
                    renewAttempt()
                }
            }
        } else {
            agreement.check()
        }
        agreed = agreement.checked
    }

    /// 未勾选时弹 LoginAgreeConfirm；同意后记下点击时刻并继续 next。
    internal func withAgreement(oauth: Bool = false, _ next: @escaping () -> Void) {
        guard acceptingInput, dialog == nil else { return }
        agreement.tapLogin()
        if agreement.consumeProceed() {
            next()
            return
        }
        confirmation = oauth ? .oauth : .getCode
        afterConfirm = (service.attemptOwner, next)
        dialog = .agreeConfirm
    }

    func confirmAgreement() {
        guard dialog == .agreeConfirm, let pending = afterConfirm else { return }
        guard acceptingInput, pending.owner.isValid else {
            cancelAgreement()
            return
        }
        afterConfirm = nil
        agreement.confirm(nowMillis: service.now)
        agreed = true
        dialog = nil
        if agreement.consumeProceed() {
            pending.action()
        }
    }

    func cancelAgreement() {
        guard dialog == .agreeConfirm else { return }
        agreement.cancel()
        afterConfirm = nil
        dialog = nil
    }

    /// 确认框里的协议链接（共性 8）：关闭确认框（不算同意）并打开协议正文。
    func openAgreementFromConfirm(_ type: String) {
        guard acceptingInput, dialog == .agreeConfirm else { return }
        let valid = afterConfirm?.owner.isValid == true
        cancelAgreement()
        if valid {
            config.onAgreement(type)
        }
    }

    // MARK: - 导航

    /// 左上角：验证码步回手机号步（作废本次尝试）；手机号步关闭登录页。
    func closeOrBack() {
        guard acceptingInput else { return }
        if step == .code {
            backToPhone()
        } else {
            config.onClose()
        }
    }

    func backToPhone() {
        guard acceptingInput else { return }
        renewAttempt()
        invalidateInput()
        step = .phone
        codeError = ""
    }

    /// 页面出现（含从协议页等返回）：立即按当前时钟与截止时间重算倒计时与限流状态；还有没走完的就重启计时（共性 20）。
    func appeared() {
        if !presented {
            pageOwner = service.attemptOwner
            presented = true
        }
        guard acceptingInput else { return }
        now = service.now
        // 离开期间走完的限流不补播（D10-2767）。
        limitTracked = sendRateLimited
        if countdownActive {
            startTicking()
        }
        if config.sessionExpired {
            config.carrier?.cancel()
            config.sessionExpired = false
            toast = CouliToastMessage(text(LoginKeys.sessionExpired), icon: .warning)
        } else {
            prepareCarrierLogin()
        }
    }
}
