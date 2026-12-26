import ClientCore
import CouliNetwork
import Foundation

/// 埋点上报（03 §4.7；契约 POST /v1/events）：一批发一次，只有 code=0 才算受理。
///
/// - 登录账号的批次只带它自己的令牌，此刻登录的不是它就不发；游客批次不带令牌。
/// - 撤回同意、切换环境：票据作废，在途请求取消，迟到的结果不写回队列。
/// - 被限流按 Retry-After 停，最短 60 秒；其他发出去的失败停一个定时周期，免得每来十条就试一次。没有发出的不停。
@MainActor
final class AppEventsUploader {
    static let operationId = "ingestEvents"
    static let rateLimitPauseMillis: Int64 = 60000
    static let rateLimitedCode = 42901
    static let tooManyRequests = 429

    private let client: ApiClient
    private let ownership: () -> RequestOwnership
    private let pause: RetryAfterGate

    init(client: ApiClient, ownership: @escaping () -> RequestOwnership, pause: RetryAfterGate? = nil) {
        self.client = client
        self.ownership = ownership
        self.pause = pause ?? RetryAfterGate()
    }

    func upload(_ events: [String], _ ticket: TrackerUploadTicket, done: @escaping (Bool) -> Void) {
        guard !pause.active, ticket.isValid, let owner = owner(of: ticket) else {
            done(false)
            return
        }
        let call = ApiCall(operationId: Self.operationId, body: "{\"events\":[" + events.joined(separator: ",") + "]}")
        let task = Task { @MainActor [client, pause] in
            let result = await client.sendDetached(call, as: owner, isValid: { ticket.isValid })
            pause.start(Self.pauseMillis(result))
            if case .success = result {
                done(true)
            } else {
                done(false)
            }
        }
        ticket.onCancel { task.cancel() }
    }

    /// 这一批带谁的身份发；登录的已不是它、或之后切过环境为 nil。
    private func owner(of ticket: TrackerUploadTicket) -> DetachedOwner? {
        guard let account = ticket.account else {
            return .guest(epoch: ticket.clientTicket ?? client.invalidationTicket)
        }
        let now = ownership()
        guard now.account == account, ticket.clientTicket == nil || ticket.clientTicket == now.epoch else {
            return nil
        }
        return .member(now)
    }

    static func pauseMillis(_ result: ApiResult) -> Int64 {
        switch result {
        case .success, .localReject:
            0
        case let .failure(code, _, _, _, effect, _) where code == rateLimitedCode:
            max(effect.disableMillis ?? 0, rateLimitPauseMillis)
        case let .transportFailure(_, status, _, _) where status == tooManyRequests:
            rateLimitPauseMillis
        default:
            TrackerUploadTimer.intervalMillis
        }
    }
}
