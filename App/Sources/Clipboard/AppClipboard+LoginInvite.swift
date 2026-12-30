import Clipboard
import Foundation
import Login
import Privacy
import Router

extension AppClipboard {
    /// 登录页的邀请码【粘贴】（每个登录页一份；限流时置灰）。点击时绑定这个登录页实例与前台轮次，交付时复核（共性第 28 条）。
    func makeLoginInvitePaste() -> LoginInvitePaste {
        let paste = LoginInvitePaste { [weak self] in
            self?.beginLoginInvitePaste()
        }
        paste.enabled = !blocked
        invitePastes.add(paste)
        return paste
    }

    /// 登录页邀请码【粘贴】被点了：捕获此刻的登录页实例、界面世代、前台轮次、会话、环境票据（共性第 2、28 条）；交付时全部复核，
    /// 页面被覆盖过（即使返回同一登录页实例，界面世代已推进）、经过后台、隐私 / 会话 / 环境变化、出现敏感浮层都丢弃（.ignored），
    /// 不覆盖返回后填写的邀请码，也不弹迟到的「未识别到邀请码」（R2-01）。
    func beginLoginInvitePaste() -> ((String?) -> LoginInvitePasteOutcome)? {
        guard let page = path.last, page.route == Self.loginRoute, deps.privacy() == .consented, overlayClear()
        else { return nil }
        counter += 1
        let id = counter
        let screen = screenGen
        let round = watcher.round
        let session = deps.sessionGeneration()
        let epoch = deps.networkEpoch()
        loginReading = id
        return { [weak self] text in
            guard let self, loginReading == id else { return .ignored }
            loginReading = nil
            guard path.last?.id == page.id, screenGen == screen, watcher.round == round,
                  overlayClear(), deps.privacy() == .consented, deps.sessionGeneration() == session,
                  deps.networkEpoch() == epoch
            else { return .ignored }
            return loginInvitePasted(text)
        }
    }

    /// 登录验证码页邀请码行【粘贴】：只抽码（BR-INV-04）。42901 禁用期内执行层也拦（共性第 6 条），给限流提示，不误报「未识别到邀请码」。
    func loginInvitePasted(_ text: String?) -> LoginInvitePasteOutcome {
        guard deps.privacy() == .consented, path.last?.route == Self.loginRoute else { return .ignored }
        guard !blockActive else {
            return .message(ClipboardDraftTexts.text(ParseResultAction.key(ParseResultAction.rateLimited)))
        }
        let decision = ManualPasteAction.decide(entry: ManualPasteAction.entryLoginInvite, text: text, rules: rules())
        guard let code = decision.code else {
            return .message(ClipboardDraftTexts.text("clipboard.login_invite.not_found"))
        }
        return .code(code)
    }
}
