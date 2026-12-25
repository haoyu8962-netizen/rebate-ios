import Foundation
import Generated

/// 后台单次发送记在谁名下。只用于 x-auth=optional 的接口：带谁的令牌，服务端就记到谁名下。
public enum DetachedOwner: Sendable, Equatable {
    /// 不带令牌，此刻有人登录也一样；`epoch` 是作废世代，之后撤回同意或切换环境即不发。
    case guest(epoch: UInt64)
    /// 只在登录的仍是这个账号时带它的令牌发。
    case member(RequestOwnership)
}

public extension ApiClient {
    /// 后台单次发送（埋点上报）：用户没有在等它，所以失败时不刷新令牌、不重新注册设备、不清会话、不导航；只有确需强更的 10405
    /// 照常进强更。拿不到设备标识不发。限流时长在 `effect.disableMillis`。
    func sendDetached(
        _ call: ApiCall, as owner: DetachedOwner, isValid: @escaping @Sendable () -> Bool
    ) async -> ApiResult {
        guard let operation = ApiOperations.byId(call.operationId), operation.auth == Self.authOptional else {
            return .localReject(reason: LocalRejectReason.invalidCall)
        }
        var call = call
        var options: RunOptions
        switch owner {
        case let .guest(epoch):
            options = RunOptions(epoch: epoch)
            call.sendsWhenIdentityUnknown = true
        case let .member(ownership):
            guard ownership.account != nil, ownership.pinsAccount else {
                return .localReject(reason: LocalRejectReason.accountUnknown)
            }
            options = RunOptions(epoch: ownership.epoch)
            options.expected = ownership
        }
        options.detached = owner
        options.callValid = isValid
        return await run(call, operation, isReplay: false, options: options)
    }
}

extension ApiClient.RunOptions {
    /// 这一次按没有会话发。
    var withoutSession: Bool {
        if case .guest = detached {
            return true
        }
        return false
    }
}

extension ApiClient {
    /// 业务错误码的下一步：普通调用走管线；后台单次发送在这里结束，不进任何恢复与导航分支。
    func nextAction(_ effect: ErrorEffect, _ data: [String: Any], _ exchange: Exchange) async -> PipelineAction {
        guard exchange.options.detached != nil else {
            return await pipelineAction(effect, data, exchange)
        }
        guard stillValid(exchange.options) else {
            return .end(LocalRejectReason.callCancelled)
        }
        if effect.kind == .forceUpdate {
            await forceUpdateUnlessCallerHandles(data, exchange.call)
            return .effect(effect)
        }
        return .effect(ErrorEffect(code: effect.code, kind: .genericError, disableMillis: effect.disableMillis))
    }
}
