import Foundation
import Generated
import Session

extension ApiClient {
    static let mergeOperation = "mergeAccount"

    /// BR-ID-06 并号。只有原账号确认弹窗能走这个入口。短信已核销，只有一次性凭据进入请求体。
    /// 在传输前检查限流及原身份，在保存令牌的锁内再次检查登录世代和撤回状态。
    public func mergeAccount(
        ticket: String, idempotencyKey: String, expected: RequestOwnership,
        sendAllowed: @escaping @Sendable () -> Bool,
        onSessionSaved: @escaping @Sendable (UInt64) -> Void
    ) async -> ApiResult {
        guard expected.pinsAccount, let account = expected.account, !account.isEmpty,
              !ticket.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, !idempotencyKey.isEmpty,
              let operation = ApiOperations.byId(Self.mergeOperation),
              let json = JSONFields.encode(["merge_ticket": ticket]), let body = String(data: json, encoding: .utf8)
        else { return .localReject(reason: LocalRejectReason.invalidCall) }
        var options = RunOptions(epoch: expected.epoch)
        options.confirmedMerge = true
        options.expected = expected
        options.sendAllowed = sendAllowed
        options.onSessionSaved = onSessionSaved
        let call = ApiCall(operationId: Self.mergeOperation, body: body,
                           idempotencyKey: idempotencyKey)
        return await run(call, operation, isReplay: false, options: options)
    }

    /// 接受的只能是另一个既有账号的完整登录响应。NSNumber 的 0 不能当作 JSON false。
    static func validMergeDestination(_ data: [String: Any], sourceAccount: String?, scope: String) -> Bool {
        guard let sourceAccount, !sourceAccount.isEmpty,
              let user = JSONFields.string(data, "user_id"), !user.isEmpty,
              user == user.trimmingCharacters(in: .whitespacesAndNewlines), user != sourceAccount,
              JSONFields.bool(data, "is_new_user") == false
        else { return false }
        return scope == SessionScope.full || scope == SessionScope.deletionOnly
    }
}
