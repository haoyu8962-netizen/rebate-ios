import CouliNetwork
import Foundation

enum AgentDelivery: Sendable {
    case frame(AgentFrame)
    case end(ApiResult)
    case malformed, tooLarge
}

@MainActor
protocol AgentServing: AnyObject {
    func cancelReply()
    func request(_ call: ApiCall) async -> ApiResult
    func replies(session: String, body: String) -> AsyncStream<AgentDelivery>
}

@MainActor
final class AgentRemote: AgentServing {
    private var transmission: Task<Void, Never>?

    func cancelReply() {
        transmission?.cancel()
        transmission = nil
    }

    private let client: ApiClient
    private let owner: RequestOwnership

    init(client: ApiClient, owner: RequestOwnership) {
        self.client = client
        self.owner = owner
    }

    func request(_ call: ApiCall) async -> ApiResult {
        await client.send(call, isValid: { !Task.isCancelled }, sendAllowed: { true }, expected: owner)
    }

    func replies(session: String, body: String) -> AsyncStream<AgentDelivery> {
        // 与服务端每轮最多 400 内容帧对应。消费端落后时中止，并按历史恢复，不默默截掉中间的卡。
        cancelReply()
        return AsyncStream(bufferingPolicy: .bufferingOldest(404)) { continuation in
            let receiver = AgentFrameReceiver()
            let task = Task { [client, owner] in
                let result = await client.sendAgentMessage(
                    session: session, body: body, expected: owner, isValid: { receiver.active },
                    receive: { bytes in
                        guard let deliveries = receiver.read(bytes) else { return false }
                        for item in deliveries {
                            guard case .enqueued = continuation.yield(item), case .frame = item else { return false }
                        }
                        return true
                    }
                )
                continuation.yield(.end(result))
                continuation.finish()
            }
            transmission = task
            continuation.onTermination = { _ in
                receiver.invalidate()
                task.cancel()
            }
        }
    }
}

final class AgentFrameReceiver: @unchecked Sendable {
    private let lock = NSLock()
    private var decoder = AgentStreamDecoder()
    private var valid = true

    var active: Bool {
        lock.withLock { valid }
    }

    func invalidate() {
        lock.withLock { valid = false }
    }

    func read(_ data: Data) -> [AgentDelivery]? {
        lock.withLock {
            guard valid else { return nil }
            var items: [AgentDelivery] = []
            do {
                try decoder.feed(data) { items.append(.frame($0)) }
            } catch {
                valid = false
                items.append(error as? AgentStreamDecoder.Failure == .tooLarge ? .tooLarge : .malformed)
            }
            return items
        }
    }
}
