import ClientCore
import Clipboard
import CouliNetwork
import Foundation
import Router

extension AppClipboard {
    static let deniedKey = "ios_clipboard_denied_at"

    /// 在有效静态配置和设备开关下，只有前台可操作的首页根页与助手页能申请自动任务。
    func importEnvironment() -> ImportEnvironment {
        var modal = currentOverlay()
        if modal == ClipboardSensitive.overlayNone,
           automatic.modal || automatic.homePopup || lookup != nil || busy || result != nil || blockActive {
            modal = "other_dialog"
        }
        let route = path.last?.route ?? tab.route
        var env = ImportEnvironment(privacyAgreed: deps.privacy() == .consented, route: route,
                                    homeRoot: homeRoot(), modal: modal, config: config)
        env.pageReady = !env.target || (path.isEmpty && automatic.page == tab.id)
        env.interactive = automatic.interactive && automatic.active
        env.focused = automatic.focused
        env.webSuppressed = path.last.map { suppressedWeb.contains($0.id) } ?? false
        if let denied = automatic.deniedAt ?? store.read(Self.deniedKey).flatMap(Int64.init), denied >= 0 {
            let now = clock()
            env.throttled = now < denied || now - denied < PermissionRequester.throttleMillis
        }
        return env
    }

    func refreshAutomaticPriority() {
        let pending = watcher.inForeground && homeRoot() && automatic.reader != nil &&
            (automatic.task != nil || watcher.pending)
        if pending != automaticPending {
            automaticPending = pending
        }
    }

    func tryAutomaticRead(_ reader: any AutomaticClipboardReader, round: Int64) {
        defer { refreshAutomaticPriority() }
        let env = importEnvironment()
        guard watcher.claim(round, environment: env, preference: autoSwitch), automatic.task == nil else { return }
        counter += 1
        let ticket = AutomaticClipboardTask(self)
        guard !ledger.containsChangeCount(ticket.changeCount) else { return }
        automatic.task = ticket
        refreshAutomaticPriority()
        readCount += 1
        let read = reader.readText { [weak self, weak ticket] response in
            guard let self, let ticket, automatic.task === ticket,
                  ticket.response == nil, ticket.request == nil else { return }
            ticket.read = nil
            ticket.response = response
            resumeAutomaticRead()
        }
        if automatic.task === ticket, ticket.response == nil, ticket.request == nil {
            ticket.read = read
        }
    }

    func automaticCurrent(_ ticket: AutomaticClipboardTask) -> Bool {
        automatic.task === ticket && watcher.inForeground && ticket.round == watcher.round
            && ticket.screen == screenGen && ticket.origin == currentOrigin() && autoSwitch.isOn
            && ticket.session == deps.sessionGeneration() && ticket.network == deps.networkEpoch()
    }

    /// 系统弹窗结束后有两种顺序，先恢复焦点或先回调。两者都到达后只消费一次。
    func resumeAutomaticRead() {
        guard let ticket = automatic.task, let response = ticket.response else { return }
        guard automaticCurrent(ticket) else { return finishAutomatic(ticket) }
        let env = importEnvironment()
        if case .denied = response {
            let now = max(0, clock())
            automatic.deniedAt = now
            try? store.write(Self.deniedKey, String(now))
            return finishAutomatic(ticket)
        }
        guard case let .text(text) = response, !text.isEmpty else { return finishAutomatic(ticket) }
        guard env.pageReady, env.privacyAgreed, env.configEnabled, !env.webSuppressed,
              !env.sensitive, env.modal == ClipboardSensitive.overlayNone else { return finishAutomatic(ticket) }
        guard env.focused, env.interactive else { return }
        ticket.response = nil
        guard env.canDeliver, system.changeCount == ticket.changeCount, !ledger.contains(text) else {
            return finishAutomatic(ticket)
        }
        handleAutomatic(text, ticket: ticket)
    }

    private func handleAutomatic(_ text: String, ticket: AutomaticClipboardTask) {
        // 限制后续正则匹配的输入。邀请与商品分别判定，不按商品的最短长度拒绝邀请码。
        guard text.utf8.count <= ParseInputService.maxTextLength * 4 else { return finishAutomatic(ticket) }
        let rules = rules()
        let domains = shareDomains()
        let items = ClipboardCandidate.extract(text, rules: rules, shareDomains: domains)
        let links = items.map(\.raw)
        if ClipboardClassifier.productRejection(text, links: links, rules: rules) == nil {
            let upload = ClipboardText.uploadText(links: links, text: text, maxLinks: rules.maxUploadLinks)
            ticket.filtered = items
            let title = ClipboardText.quotedTitle(text).flatMap { ClipboardText.productTitleHint($0, extracted: true) }
            parseAutomatic(upload, title: title, ticket: ticket)
            return
        }
        defer { finishAutomatic(ticket) }
        guard ClipboardClassifier.inviteTriggered(text, shareDomains: domains, rules: rules),
              let code = InviteCodeExtractor.extract(text) else { return }
        offerInvite(code, text: text, origin: ticket.origin, autoTask: true)
        automatic.resultID = result?.id
    }

    func finishAutomatic(_ ticket: AutomaticClipboardTask) {
        guard automatic.task === ticket else { return }
        automatic.task = nil
        ticket.cancel()
        refreshAutomaticPriority()
    }

    func cancelAutomatic(hideResult: Bool = false) {
        defer { refreshAutomaticPriority() }
        if let ticket = automatic.task {
            finishAutomatic(ticket)
        }
        if hideResult, let id = automatic.resultID {
            dismissResult(id)
            automatic.resultID = nil
        }
    }
}

extension AppClipboard {
    /// 上传前再读一次配置。自动识别有单独的取消标记，关开关不能取消用户主动发起的请求。
    private func parseAutomatic(_ upload: String, title: String?, ticket: AutomaticClipboardTask) {
        ticket.owner.set(OwnerBox.Snapshot(
            manual: ticket.id, screen: ticket.screen, origin: ticket.origin,
            foreground: true, overlayClear: true, consented: true
        ))
        let (owner, id, screen, origin) = (ticket.owner, ticket.id, ticket.screen, ticket.origin)
        let parser = parser
        ticket.request = Task { @MainActor [weak self, weak ticket] in
            guard let ticket, !Task.isCancelled else { return }
            guard self?.authorizeAutomatic(ticket) == true else {
                self?.finishAutomatic(ticket)
                return
            }
            let result = await parser.parse(upload, title: title) {
                owner.owns(manual: id, screen: screen, origin: origin)
            }
            guard let self, !Task.isCancelled, automatic.task === ticket else { return }
            ticket.request = nil
            let allowed = automaticCurrent(ticket) && importEnvironment().canDeliver && allowsCandidates(ticket)
            defer { finishAutomatic(ticket) }
            guard allowed, !result.dropped, let action = result.action else { return }
            // 已命中商品的响应与手动识别共用无返利、下架、限流与显式重试。只弹结果，不自动跳页。
            act(
                action,
                origin: origin,
                retry: ParseRetry(upload: upload, title: title, source: .automatic),
                preferSheet: true
            )
            automatic.resultID = self.result?.id
        }
    }

    private func authorizeAutomatic(_ ticket: AutomaticClipboardTask) -> Bool {
        guard automaticCurrent(ticket), importEnvironment().canDeliver, allowsCandidates(ticket),
              ticket.changeCount == system.changeCount else { return false }
        let value = ticket.filtered.map(\.raw).joined(separator: "\n")
        guard !value.isEmpty, let hash = fingerprints.digest(value, create: true),
              !history.recentlyPrompted(hash), history.record(hash) else { return false }
        parseCount += 1
        return true
    }

    func allowsCandidates(_ ticket: AutomaticClipboardTask) -> Bool {
        let current = rules()
        let domains = shareDomains()
        return ticket.filtered.allSatisfy { candidate in
            ClipboardCandidate.extract(candidate.raw, rules: current, shareDomains: domains) == [candidate]
        }
    }

    func resetAutomaticDenial() {
        automatic.deniedAt = nil
        try? store.write(Self.deniedKey, nil)
    }

    func autoPreferenceChanged(_ on: Bool) {
        if on {
            resetAutomaticDenial()
        } else {
            prompt = nil
            if automatic.reader != nil {
                watcher.consume(watcher.round)
            }
            cancelAutomatic(hideResult: true)
        }
    }

    func clipboardConfigChanged(_ value: String) {
        let json = (try? JSONSerialization.jsonObject(with: Data(value.utf8))) as? [String: Any] ?? [:]
        guard ImportEnvironment.autoReadEnabled(json) else {
            watcher.consume(watcher.round)
            cancelAutomatic(hideResult: true)
            return
        }
        guard let task = automatic.task else { return }
        let limits = ClipboardLimits.fromFeatures(json["features"] as? [String: Any] ?? [:])
        if task.filtered.contains(where: { limits.platforms?.contains($0.platform) == false }) {
            finishAutomatic(task)
        }
    }
}
