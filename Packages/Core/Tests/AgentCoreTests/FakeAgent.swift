@testable import AgentCore
import CouliNetwork
import Foundation

@MainActor
final class FakeAgent: AgentServing {
    var calls: [ApiCall] = []
    var exchanges: [(String, String)] = []
    var answers: [ApiResult] = []
    var turns: [[AgentDelivery]] = []
    var holdHistory = false
    var waitingForHistory: CheckedContinuation<Void, Never>?
    var holdConsent = false
    var waitingForConsent: CheckedContinuation<Void, Never>?
    var open = false
    var pending: AsyncStream<AgentDelivery>.Continuation?

    func request(_ call: ApiCall) async -> ApiResult {
        calls.append(call)
        if holdHistory, call.operationId == "listAgentSessionMessages" {
            await withCheckedContinuation { waitingForHistory = $0 }
        }
        if holdConsent, call.operationId == "recordConsent" {
            await withCheckedContinuation { waitingForConsent = $0 }
        }
        guard !answers.isEmpty else { return .localReject(reason: "unexpected") }
        return answers.removeFirst()
    }

    func replies(session: String, body: String) -> AsyncStream<AgentDelivery> {
        exchanges.append((session, body))
        let pair = AsyncStream.makeStream(of: AgentDelivery.self)
        if !turns.isEmpty {
            for item in turns.removeFirst() {
                pair.continuation.yield(item)
            }
        }
        if open {
            pending = pair.continuation
        } else {
            pair.continuation.finish()
        }
        return pair.stream
    }

    func cancelReply() {
        pending?.finish()
    }

    var operations: [String] {
        calls.map(\.operationId)
    }
}
