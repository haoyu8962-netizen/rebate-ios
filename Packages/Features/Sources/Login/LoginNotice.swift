import DesignSystem

/// 同样的提示可能连续出现。每一次操作只消费弹出时的请求。
struct LoginNotice: Equatable {
    let id: Int
    let titleKey: String
    let messageKey: String?
    let cancelKey: String
    let contactKey: String
}

extension LoginViewModel {
    var loginNotice: LoginNotice? {
        switch dialog {
        case let .blocked(title), let .blockedSending(title):
            LoginNotice(id: dialogID, titleKey: title,
                        messageKey: dialog == .blockedSending(title) ? LoginKeys.blockedSending : LoginKeys
                            .riskBlockedDesc,
                        cancelKey: LoginKeys.riskBlockedOK, contactKey: LoginKeys.appeal)
        case let .oauthBlocked(title):
            // 第三方登录不展示短信注册的专用说明。
            LoginNotice(id: dialogID, titleKey: title, messageKey: nil,
                        cancelKey: LoginKeys.riskBlockedOK, contactKey: LoginKeys.appeal)
        case .deletionProcessing:
            LoginNotice(id: dialogID, titleKey: LoginKeys.deletionTitle, messageKey: LoginKeys.deletionBody,
                        cancelKey: LoginKeys.deletionOK, contactKey: LoginKeys.deletionCS)
        case .agreeConfirm, nil:
            nil
        }
    }

    func noticeText(_ notice: LoginNotice) -> CouliConfirmationText {
        CouliConfirmationText(title: text(notice.titleKey), message: notice.messageKey.map { text($0) },
                              cancel: text(notice.cancelKey), confirm: text(notice.contactKey), destructive: false)
    }

    func handleNotice(_ notice: LoginNotice, contact: Bool) {
        guard acceptingInput, loginNotice == notice else { return }
        dialog = nil
        if contact {
            config.onCustomerService()
        }
    }

    func showToast(_ key: String?, _ trace6: String) {
        let message = format(key ?? LoginKeys.generic, "trace6", trace6)
        if !message.isEmpty {
            toast = CouliToastMessage(message, icon: .warning)
        }
    }
}

/// 同意登录弹窗有四个出口。读屏返回与点取消走同一个操作。
struct LoginAgreementActions {
    let confirm: () -> Void
    let cancel: () -> Void
    let open: (String) -> Void
}

extension LoginViewModel {
    var agreementActions: LoginAgreementActions {
        let id = dialogID
        return LoginAgreementActions(
            confirm: { [weak self] in
                guard self?.dialogID == id else { return }
                self?.confirmAgreement()
            },
            cancel: { [weak self] in
                guard self?.dialogID == id else { return }
                self?.cancelAgreement()
            },
            open: { [weak self] type in
                guard self?.dialogID == id else { return }
                self?.openAgreementFromConfirm(type)
            }
        )
    }
}
