import Foundation
import Generated

public extension ApiClient {
    func sendAgentMessage(
        session: String, body: String, expected: RequestOwnership,
        isValid: @escaping @Sendable () -> Bool, receive: @escaping @Sendable (Data) -> Bool
    ) async -> ApiResult {
        let call = ApiCall(operationId: "sendAgentMessage", pathParams: ["id": session], body: body)
        guard let operation = ApiOperations.byId(call.operationId) else {
            return .localReject(reason: LocalRejectReason.invalidCall)
        }
        var options = RunOptions(epoch: expected.epoch)
        options.expected = expected
        options.callValid = isValid
        options.receiveAgentBytes = { [weak self] bytes in
            guard let self, isCurrent(expected.epoch), currentGeneration == expected.generation,
                  isValid() else { return false }
            return receive(bytes)
        }
        return await run(call, operation, isReplay: false, options: options)
    }
}

extension ApiClient {
    func agentResponse(_ outcome: TransportOutcome, ready: Ready, options: RunOptions) -> ApiResult? {
        if options.receiveAgentBytes != nil, case let .response(200, headers, _) = outcome,
           HttpTransport.isEventStream(headers) {
            guard stillValid(options), ready.generation == currentGeneration else {
                return rejected(LocalRejectReason.callCancelled, options)
            }
            // 只有专用的流接口到这里。业务终态由 done / error 帧确定，JSON 错误仍走下方原管线。
            return .success(data: nil, traceId: nil, idempotencyKey: nil)
        }
        return nil
    }
}
