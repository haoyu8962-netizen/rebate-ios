import Foundation

extension ApiClient {
    /// BR-ID-11。未决定或处于基本模式时，连不传网络快照的本地身份查询也不能读令牌。
    /// 先使原请求失效再取消传输，不清令牌、不改登录世代，也不解除撤回清理的独立屏障。
    @MainActor
    public func setPrivacyConsent(_ granted: Bool) {
        if granted {
            lock.withLock { privacyPaused = false }
        } else if !lock.withLock({ privacyPaused }) {
            transport.closeAll {
                lock.withLock {
                    privacyPaused = true
                    epoch &+= 1
                }
            }
        }
    }

    /// BR-ID-11、12 / 13 §13.11。仅服务端明确要求用户级隐私补同意时等待，沿用同一次请求和幂等键。
    /// 10002 刷新和 10402 设备恢复各自的重试限制保持原样。二次 10004 回业务层，不循环弹窗。
    func privacyReplay(_ effect: ErrorEffect, _ exchange: Exchange) async -> RunOptions? {
        let options = exchange.options
        let ready = exchange.ready
        guard effect.code == 10004, effect.consentType == "privacy",
              effect.kind == .consent || effect.kind == .guideOnly,
              ["login", "phone", "realname"].contains(exchange.operation.auth),
              options.detached == nil, !options.privacyRetried, !Task.isCancelled,
              ready.accessToken != nil, let account = ready.account, !account.isEmpty,
              ready.generation == currentGeneration, stillValid(options) else { return nil }
        let owner = RequestOwnership(account: account, generation: ready.generation, epoch: options.epoch)
        // 敏感操作和作废请求也需要提示。点击同意不会替用户再次提交这些操作。
        guard await hooks.privacyConsent(owner), effect.kind == .consent, effect.replay == .sameKey,
              !exchange.operation.sensitiveOperation, !options.guideOnlyPrerequisites, options.held == nil,
              !Task.isCancelled, ready.generation == currentGeneration, stillValid(options) else { return nil }
        var replay = options
        replay.privacyRetried = true
        replay.expected = owner
        return replay
    }
}
