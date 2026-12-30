import CouliNetwork
import DesignSystem
import Foundation

extension BindPhoneController {
    /// 只在产生确认弹窗的同一次页面展示中有效。票据本身只保存在弹窗里。
    struct MergePermit {
        let id: Int
        let page: Int
        let form: Int
        let issued: Int64
        var retryMessage: String?
    }

    /// 并号正文（{provider_name}：本会话最近一次第三方登录的方式；不知道时用契约 fallback）。
    public func mergeBody() -> String {
        if let retryMessage = mergePermit?.retryMessage {
            return text(retryMessage)
        }
        let name = hooks.providerName(owner.request.generation) ?? ""
        return texts.format(BindPhoneKeys.mergeBody, ["provider_name": name])
    }

    func offerMerge(ticket: String, masked: String, page: Int) {
        // 收到 mergeable 时验证码已经核销。即使弹窗被其他页面盖住，也不能再用它提交。
        code = ""
        if showingCode, let normalizedPhone, !service.hasReceivedCode(owner, phone: normalizedPhone) {
            codeExpired = true
        }
        guard permitted(page), service.isCurrent(owner), !ticket.isEmpty else { return }
        let id = nextId()
        mergePermit = MergePermit(id: id, page: page, form: formGen, issued: service.clock())
        dialog = .merge(ticket: ticket, phone: masked, id: id)
    }

    func discardMerge() {
        guard case .merge = dialog else { return }
        mergePermit = nil
        dialog = nil
        code = ""
        codeError = nil
    }

    public func cancelMerge(dialogId: Int) {
        guard alive, case .merge = dialog, dialog?.id == dialogId else { return }
        if mergePermit?.retryMessage != nil {
            notice = nil
        }
        discardMerge()
        if showingCode, codeExpired {
            codeError = text("bind_phone.code.used")
        }
    }

    public func confirmMerge(dialogId: Int) {
        guard alive, case let .merge(ticket, phone, id) = dialog, id == dialogId,
              let permit = mergePermit, permit.id == id else { return }
        discardMerge()
        guard permitted(permit.page), formGen == permit.form, !submitting, service.isCurrent(owner) else { return }
        let now = service.clock()
        guard now >= permit.issued, now - permit.issued < 300_000 else {
            notice = show("error.30411", trace6: "")
            return
        }
        guard service.onMerged != nil, service.onMergeSessionLost != nil else {
            toast = CouliToastMessage(text(BindPhoneKeys.mergeUnavailable))
            return
        }
        submitting = true
        notice = nil
        service.merge(ticket, source: owner, page: entryId) { [weak self] message, trace in
            guard let self, alive else { return }
            submitting = false
            guard let message, permitted(permit.page), formGen == permit.form, service.isCurrent(owner) else { return }
            notice = show(message, trace6: trace)
            if message == "bind_phone.merge.verify_target" || message == "bind_phone.merge.offline" {
                offerRetry(permit, ticket: ticket, phone: phone, message: message)
            }
        }
    }

    /// 10010 或已确定没有提交时，用户可再次确认。保留原到期时刻，旧按钮不可重放。
    private func offerRetry(_ original: MergePermit, ticket: String, phone: String, message: String) {
        let now = service.clock()
        guard now >= original.issued, now - original.issued < 300_000, dialog == nil else { return }
        let id = nextId()
        mergePermit = MergePermit(id: id, page: original.page, form: original.form,
                                  issued: original.issued, retryMessage: message)
        dialog = .merge(ticket: ticket, phone: phone, id: id)
    }
}

extension BindPhoneService {
    /// 仅绑定已有手机号的明确确认可触发。换号不经过这里；票据不写历史、摘要或待确认存储。
    func merge(_ ticket: String, source: BindPhoneOwner, page: UUID,
               completion: @escaping (String?, String) -> Void) {
        guard isCurrent(source), let account = source.account, !writing.contains(account),
              !writeGated(source), !ticket.isEmpty else {
            completion(LoginService.genericKey, "")
            return
        }
        writing.insert(account)
        let saved = SavedGeneration()
        let call = ApiCall(operationId: "mergeAccount", body: LoginService.json(["merge_ticket": ticket]),
                           idempotencyKey: newKey())
        Task { @MainActor in
            defer { writing.remove(account) }
            let result = await client.send(call, isValid: { true }, onSessionSaved: { saved.record($0) },
                                           expected: source.request)
            guard let generation = saved.value, case .success = result else {
                let error = mergeFailure(result, source: source, page: page)
                completion(error.0, error.1)
                return
            }
            if generation == client.sessionGeneration {
                onMerged?(source, page, generation)
            }
            completion(nil, "")
        }
    }

    private func mergeFailure(_ result: ApiResult, source: BindPhoneOwner, page: UUID) -> (String?, String) {
        switch result {
        case let .sessionNotSaved(reason, trace):
            // 源账号可能已停用。不能显示成功，也不能清除期间用户另行登录的新会话。
            if [LocalRejectReason.invalidSessionTokens, LocalRejectReason.sessionSaveFailed].contains(reason) {
                endUncertainMerge(source, page)
            }
            return (LoginService.genericKey, LoginService.trace6(trace))
        case .localReject(reason: LocalRejectReason.mergeNotSubmitted):
            return ("bind_phone.merge.offline", "")
        case .transportFailure:
            // 并入可能已经成功，源会话可能已被吊销。重新登录，不更换请求键重做并号。
            endUncertainMerge(source, page)
            return (nil, "")
        case let .failure(code, _, _, trace, _, _):
            // 10010 属于目标账号。这里不为源账号启动加验。
            if code == 10010 {
                return ("bind_phone.merge.verify_target", "")
            }
            let key = [20001, 30411, 10405].contains(code) ? "error.\(code)" : LoginService.genericKey
            return (key, LoginService.trace6(trace))
        default:
            return (LoginService.genericKey, "")
        }
    }

    private func endUncertainMerge(_ source: BindPhoneOwner, _ page: UUID) {
        guard isCurrent(source), client.signOut(expectedGeneration: source.request.generation) != .superseded else {
            return
        }
        onMergeSessionLost?(source, page)
    }
}
