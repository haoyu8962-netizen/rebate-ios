#if !COULI_CARRIER_LINK || !STAGING || !DEBUG
#error("Number authentication is not available in the distribution build.")
#endif

import ATAuthSDK
import DesignSystem
import Login
import SwiftUI
import UIKit

struct NumberAuthDocuments {
    let versions: LegalVersions
    let agreement: URL
    let privacy: URL

    init(inputs: NumberAuthInputs) {
        versions = inputs.versions
        agreement = inputs.agreement
        privacy = inputs.privacy
    }
}

/// 运营商负责脱敏号码、来源、登录按钮和运营商协议。App 只使用公开的样式与挂载接口。
@MainActor
final class NumberAuthPage {
    typealias Action = @MainActor (CarrierPageAction) -> Void
    private let documents: NumberAuthDocuments
    private let texts = AppLoginTexts()
    private var action: Action?
    private var invite: UIHostingController<LoginInviteBanner>?
    private(set) var fits = true

    init(documents: NumberAuthDocuments, action: @escaping Action) {
        self.documents = documents
        self.action = action
    }

    func build(_ page: CarrierLoginPresentation) -> TXCustomModel {
        let model = TXCustomModel()
        model.hideNavBackItem = false
        model.navIsHidden = false
        model.sloganIsHidden = false
        model.changeBtnIsHidden = false
        model.navMoreView = help()
        var title = texts.text(LoginKeys.brand)
        if page.previousMethod == "carrier_one_tap" {
            title += " · " + texts.text("login.last_method_tag")
        }
        model.navTitle = NSAttributedString(string: title)
        // 退回凑狸登录页后由系统按钮提供已开放的第三方登录。
        let alternate = page.alternateProviders.isEmpty ? LoginKeys.title : LoginKeys.otherMethods
        model.changeBtnTitle = NSAttributedString(string: texts.text(alternate))
        consent(model, page: page)
        if let banner = page.inviteBanner {
            attach(banner, to: model)
        }
        return model
    }

    func detach() {
        action = nil
        invite?.viewIfLoaded?.removeFromSuperview()
        invite = nil
    }

    private func consent(_ model: TXCustomModel, page: CarrierLoginPresentation) {
        model.checkBoxIsHidden = false
        model.checkBoxIsChecked = false
        model.privacyOperatorIndex = 0
        model.privacyVCIsCustomized = false
        model.privacyOne = [texts.text(LoginKeys.agreeAgreement), documents.agreement.absoluteString]
        model.privacyTwo = [texts.text(LoginKeys.agreePrivacy), documents.privacy.absoluteString]
        let prefix = texts.text(LoginKeys.agreePrefix)
        let suffix = texts.text(LoginKeys.agreeSuffix) + texts.text(LoginKeys.agreeHint)
        model.privacyPreText = prefix
        model.privacySufText = suffix
        model.privacyAlertIsNeedShow = true
        model.privacyAlertIsNeedAutoLogin = true
        model.privacyAlertCloseButtonIsNeedShow = true
        model.privacyAlertTitleContent = texts.text(page.confirmation.titleKey)
        model.privacyAlertPreText = prefix
        model.privacyAlertSufText = suffix
        model.privacyAlertBtnContent = texts.text(page.confirmation.primaryKey)
    }

    private func help() -> UIButton {
        let button = UIButton(type: .system)
        button.setTitle(texts.text(LoginKeys.help), for: .normal)
        button.accessibilityIdentifier = "login.carrier.help"
        button.addAction(UIAction { [weak self] _ in self?.action?(.help) }, for: .touchUpInside)
        button.sizeToFit()
        button.bounds.size.height = max(button.bounds.size.height, CouliHitTarget.minimum)
        return button
    }

    private func attach(_ banner: LoginInviteBanner, to model: TXCustomModel) {
        let host = UIHostingController(rootView: banner)
        invite = host
        fits = false
        host.view.backgroundColor = .clear
        host.view.isHidden = true
        model.customViewBlock = { [weak self] container in
            guard let self, let view = invite?.view else { return }
            container.addSubview(view)
        }
        model.customViewLayoutBlock = { [weak self] _, content, _, _, logo, slogan, number, login, change, privacy in
            let layout = NumberAuthLayout(bounds: CGRect(origin: .zero, size: content.size),
                                          reserved: [logo, slogan, number, login, change], privacy: privacy)
            self?.place(layout)
        }
    }

    private func place(_ layout: NumberAuthLayout) {
        guard let invite, !layout.bounds.isEmpty else { return }
        let inset = CouliSpacing.s4
        let available = max(0, layout.bounds.width - 2 * inset)
        let size = invite.sizeThatFits(in: CGSize(width: available, height: .greatestFiniteMagnitude))
        guard size.height > 0 else {
            fits = true
            invite.view.isHidden = true
            return
        }
        guard let frame = layout.placement(for: size.height, margin: inset) else {
            fits = false
            invite.view.isHidden = true
            Task { @MainActor [weak self] in
                guard let self, !fits else { return }
                action?(.sms)
            }
            return
        }
        invite.view.frame = frame
        invite.view.isHidden = false
        fits = true
    }
}
