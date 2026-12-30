import CouliNetwork
import Foundation
import MeCore
import Router

/// BR-ID-10 推送只回查落点，不修改站内信已读状态。
enum PushMessage {
    static func isValid(_ id: String) -> Bool {
        guard id.utf8.count == 36, let uuid = UUID(uuidString: id)?.uuid else { return false }
        return uuid.6 >> 4 == 7 && uuid.8 >> 6 == 2
    }

    static func decode(_ result: ApiResult, matching id: String) -> PushLookupResult {
        if case .failure(code: 30701, msg: _, data: _, traceId: _, effect: _, idempotencyKey: _) = result {
            return .notFound
        }
        guard case let .success(data?, _, _) = result,
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              object["message_id"] as? String == id else { return .failed }
        if object["route"] is NSNull {
            return .found(route: nil, params: [:])
        }
        guard let target = object["route"] as? [String: Any],
              let route = target["route"] as? String, !route.isEmpty,
              let raw = target["params"] as? [String: Any],
              let params = JSONValue.object(from: raw) else { return .failed }
        return .found(route: route, params: params)
    }
}

extension AppMe {
    @discardableResult
    func openPush(_ messageId: String) -> Task<Void, Never>? {
        guard PushMessage.isValid(messageId) else { return nil }
        // 闸门放行前不读账号或令牌，只记进程内的世代。等待中切换过会话时不向新账号回查旧消息。
        let generation = client.sessionGeneration
        let landing = PushLanding { [weak self] messageId in
            guard let self else { return .failed }
            return await lookupMessage(messageId, generation: generation)
        }
        return routing.handlePush(
            messageId: messageId, coldStart: !routing.shellReady && !routing.wasBackgrounded, using: landing
        )
    }

    private func lookupMessage(_ id: String, generation: UInt64) async -> PushLookupResult {
        guard !Task.isCancelled, client.sessionGeneration == generation,
              privacy.routerPrivacy == .consented else { return .failed }
        let owner = computeIdentity()
        guard owner.member, let request = owner.request, request.generation == generation,
              request.account != nil, isCurrent(owner), sessionScope() == "full" else { return .failed }
        let call = ApiCall(operationId: "getMessage", pathParams: ["message_id": id], requiresSession: true)
        let result = await deps.api.send(
            call, isValid: { !Task.isCancelled }, sendAllowed: { true }, expected: request
        )
        guard !Task.isCancelled, isCurrent(owner), sessionScope() == "full" else { return .failed }
        return PushMessage.decode(result, matching: id)
    }
}
