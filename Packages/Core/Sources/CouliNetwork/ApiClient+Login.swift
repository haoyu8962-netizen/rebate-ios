import Foundation
import Generated
import Session

/// 登录响应的令牌保存与清会话（10404）。
extension ApiClient {
    /// APP-18。仅在共享契约生成了正式、签名且不可重试的未登录写操作后开放。
    public static let carrierLoginOperation = "loginOneTap"

    public static var supportsCarrierLogin: Bool {
        guard let operation = ApiOperations.byId(carrierLoginOperation) else { return false }
        return !operation.planned && operation.method == "POST" && operation.signed
            && operation.auth == "none" && !operation.idempotent && !operation.sensitiveOperation
            && operation.stepUp == nil && operation.minVersionGate == .exempt
            && Set(operation.sessionScopes) == ["full", "deletion_only"]
            && Set(operation.errorCodes).isSuperset(of: [20001, 20004, 50305, 44001, 10405])
    }

    // MARK: - 设备还没注册（BR-ID-11）

    /// 用户点登录或获取验证码会发的操作。与 `loginOperations`（响应里带登录令牌、要保存会话的操作）不是同一份清单。
    /// `loginOneTap`（本机号码一键登录）在当前锁定的契约里还没有，契约接入后自动生效。
    static let loginTapOperations: Set<String> = [
        "sendSmsCode", "createOauthAttempt",
        "loginBySms", "loginByWechat", "loginByApple", "loginByHuawei", carrierLoginOperation,
    ]

    /// 本地结束的调用原样返回；登录类操作因设备还没注册而没发出时先通知一次（`NetworkHooks.loginDeviceMissing`）。
    func notingMissingDevice(_ result: ApiResult, _ operation: ApiOperation) -> ApiResult {
        if result == .localReject(reason: LocalRejectReason.deviceNotReady),
           Self.loginTapOperations.contains(operation.operationId) {
            hooks.loginDeviceMissing()
        }
        return result
    }

    /// 成功回包先结束敏感请求的未决键。登录和并号还需在原归属下保存令牌。
    func finishSuccess(_ operation: ApiOperation, _ envelope: Envelope, _ ready: Ready,
                       _ options: RunOptions, headers: [String: String]) async -> ApiResult {
        if let held = options.held {
            pendingKeys.onResponse(
                key: held.key, kind: PendingKeyStore.envelopeSuccess, account: held.account, callOwner: held.owner
            )
        }
        // 登录：会话保存成功才算登录成功（R1-11）。
        if case let .notSaved(reason) = await captureLogin(
            operation, envelope.data, epoch: options.epoch, generation: ready.generation, valid: options.callValid,
            saved: options.onSessionSaved, sourceAccount: ready.account
        ) {
            return .sessionNotSaved(reason: reason, traceId: envelope.traceId)
        }
        if ["loginBySms", Self.carrierLoginOperation].contains(operation.operationId),
           let data = envelope.data as? [String: Any],
           let invite = data["invite_bind"] as? [String: Any], JSONFields.string(invite, "result") == "failed",
           JSONFields.int(invite, "code") == 42901 {
            options.onInviteRetryAfter?(ErrorActionMapper.retryAfterMillis(headers))
        }
        return .success(
            data: JSONFields.encode(envelope.data), traceId: envelope.traceId, idempotencyKey: ready.idempotencyKey
        )
    }

    static let loginOperations: Set<String> = [
        "loginBySms", "loginByWechat", "loginByApple", "loginByHuawei", carrierLoginOperation, mergeOperation,
    ]

    // MARK: - 登录响应

    /// 登录响应的令牌保存结果。
    enum LoginCapture: Equatable {
        /// 不是登录接口。
        case notLogin
        case saved
        /// 没有保存：原因（`LocalRejectReason` 的 session_save_failed、invalid_session_tokens、session_changed、
        /// call_cancelled）。
        case notSaved(String)
    }

    private struct LoginPayload {
        let access: String
        let refresh: String
        let scope: String
        let account: String?
    }

    private static func loginPayload(_ operation: ApiOperation, _ data: Any?, sourceAccount: String?)
        -> LoginPayload? {
        guard let object = data as? [String: Any],
              let pair = object["tokens"] as? [String: Any],
              let access = JSONFields.string(pair, "access_token"), !access.isEmpty,
              let refresh = JSONFields.string(pair, "refresh_token"), !refresh.isEmpty,
              let scope = JSONFields.string(pair, "session_scope"), !scope.isEmpty
        else {
            return nil
        }
        if operation.operationId == Self.mergeOperation,
           !Self.validMergeDestination(object, sourceAccount: sourceAccount, scope: scope) {
            return nil
        }
        return LoginPayload(
            access: access,
            refresh: refresh,
            scope: scope,
            account: JSONFields.string(object, "user_id")
        )
    }

    /// 登录成功：令牌在 data.tokens（LoginResponse），账号是 data.user_id；保存成功才换代、才算登录成功（R1-11）。
    /// 只在请求所属的作废世代与会话世代仍是当前、凭据可读时保存（lessons 23）：作废、退出、换账号之后到达的结果丢弃，
    /// 不覆盖新会话；调用方给了有效性（`send(_:isValid:)`）时在同一把锁里一并核对（APP-05a 共性 1）。强更状态按处理响应这一刻的最新值判断（lessons 28）：未知期间拿到 deletion_only
    /// 按「低于」处理。
    func captureLogin(
        _ operation: ApiOperation,
        _ data: Any?,
        epoch started: UInt64,
        generation session: UInt64,
        valid callValid: (@Sendable () -> Bool)? = nil,
        saved onSaved: (@Sendable (UInt64) -> Void)? = nil,
        sourceAccount: String? = nil
    ) async -> LoginCapture {
        guard Self.loginOperations.contains(operation.operationId) else {
            return .notLogin
        }
        guard let payload = Self.loginPayload(operation, data, sourceAccount: sourceAccount) else {
            return .notSaved(LocalRejectReason.invalidSessionTokens)
        }
        let account = payload.account
        let state = await readContext()
        guard state.privacy == PrivacyRaw.full, state.credentialsReadable else {
            return .notSaved(LocalRejectReason.callCancelled)
        }
        let saved: LoginCapture = lock.withLock {
            guard epoch == started else {
                return .notSaved(LocalRejectReason.callCancelled)
            }
            // 调用方的归属（APP-05a 共性 1、24）：登录尝试已作废（换号、取消、登录页出栈）时，迟到的成功响应不保存会话。
            // 核对与保存在同一把锁里；登录尝试的作废也在这把锁里完成（`withLoginCommitLock`），不会插在核对之后、写入之前：
            // 作废要么先于核对（不保存），要么等保存完成之后才生效（会话已保存，调用方按「只同步会话、不恢复待办」处理）。
            guard callValid?() ?? true else {
                return .notSaved(LocalRejectReason.callCancelled)
            }
            guard generation == session else {
                return .notSaved(LocalRejectReason.sessionChanged)
            }
            do {
                // 四项写入 = 一次新登录：生成新的持久化登录世代，与令牌同一个条目、同一次写入（FU-IOS-0712）
                try tokens.save(
                    access: payload.access,
                    refresh: payload.refresh,
                    scope: payload.scope,
                    account: account
                )
            } catch {
                return .notSaved(LocalRejectReason.sessionSaveFailed)
            }
            generation &+= 1
            revokedSession = nil
            // 新会话已覆盖存储里的条目：「已按损坏处理」随之失效，之后再损坏重新按清会话处理（D10-1716 ②）
            sessionChanges.corruptEntryHandled = false
            onSaved?(generation)
            return .saved
        }
        guard saved == .saved else {
            return saved
        }
        postSessionChange(.saved)
        if let account, !account.isEmpty {
            pendingKeys.coldStart(account: account)
        } else {
            pendingKeys.signOut()
        }
        if payload.scope == SessionScope.deletionOnly, state.update == UpdateRaw.unknown {
            await hooks.onForceUpdate(nil)
        }
        return .saved
    }

    // MARK: - 清会话（10404）

    /// 清会话（10404 等）：只清本次调用所属的那一代，已换代的新会话不动；删除失败时内存里作废并持续重试。
    /// 返回清理之后的会话世代（会话失效 Effect 的归属，APP-05a 共性 26）；世代已变、没有清理时为 nil——清理是否发生与归属
    /// 哪一代在同一把锁里定下，调用方不要事后再读当前世代补作归属。
    @discardableResult
    func clearSession(ifGeneration value: UInt64) -> UInt64? {
        let (cleared, retry): (UInt64?, Bool) = lock.withLock {
            guard generation == value else {
                return (nil, false)
            }
            let retry = clearSessionLocked()
            return (generation, retry)
        }
        if retry {
            scheduleRevokedRetry()
        }
        if cleared != nil {
            postSessionChange(.cleared)
        }
        return cleared
    }

    // MARK: - 登出（APP-05a 共性 23）

    /// 登出的本机清理：在保存登录会话的同一把锁里核对预期的会话世代，再删除会话。
    /// - 世代没变：删除会话并换代（`signedOut`）；
    /// - 世代变了、此刻没有会话（原会话已被 10404 / 刷新失败清除）：不删任何东西（`alreadyCleared`），调用方照样完成登出收尾；
    /// - 世代变了、已有新会话（等待期间重新登录）：不动新会话（`superseded`）。
    public func signOut(expectedGeneration: UInt64) -> SignOutOutcome {
        let (outcome, retry): (SignOutOutcome, Bool) = withSessionLock {
            if generation == expectedGeneration {
                return (.signedOut, clearSessionLocked())
            }
            // 撤回禁读屏障竖着（撤回同意 / 切换环境的清理期间，r3f NEW-01）：不读令牌。此时不可能已有新登录（登录保存要求凭据可读），
            // 原会话随撤回清理删除，按已清除收尾。
            if readBarrier {
                return (.alreadyCleared, false)
            }
            return readSessionLocked() == SessionRead.none ? (.alreadyCleared, false) : (.superseded, false)
        }
        if retry {
            scheduleRevokedRetry()
        }
        if outcome != .superseded {
            pendingKeys.signOut()
        }
        if outcome == .signedOut {
            postSessionChange(.cleared)
        }
        return outcome
    }
}

public extension ApiClient {
    /// 登录尝试的发送（APP-05a 共性 1、24；APP-04 共性 68）：`isValid` 同 `send(_:isValid:)`，并在保存登录会话的同一把锁里
    /// 再核对一次；保存成功时在这把锁里以保存后的会话世代调用 `onSessionSaved`（只做记录，不得回调 ApiClient）。
    /// `onWritten`：请求确实写出过（`RunOptions.onWritten`），在结果返回之前调用。
    func send(
        _ call: ApiCall,
        isValid: @escaping @Sendable () -> Bool,
        onSessionSaved: @escaping @Sendable (UInt64) -> Void,
        onInviteRetryAfter: (@Sendable (Int64) -> Void)? = nil,
        onWritten: (@Sendable () -> Void)? = nil
    ) async -> ApiResult {
        guard let operation = ApiOperations.byId(call.operationId) else {
            return .localReject(reason: LocalRejectReason.invalidCall)
        }
        var options = RunOptions(epoch: currentEpoch)
        options.callValid = isValid
        options.onSessionSaved = onSessionSaved
        options.onWritten = onWritten
        options.onInviteRetryAfter = onInviteRetryAfter
        return await run(call, operation, isReplay: false, options: options)
    }

    /// 第三方登录的发送（APP-05b 共性第 1 条）：同上，另带授权流程开始时固定的请求归属 `expected`——首次绑定前、组请求后、实际写出前都只
    /// 比较（会话世代、作废世代；`pinsAccount` 时还有账号——第三方登录传 `sessionOnly`，不核账号，D10-1707），授权等待期间别处保存了
    /// 另一会话（或退出）时零发送（session_changed），之后保存会话时在写令牌的同一把锁里核对的也是这一份世代（`captureLogin`），
    /// 不会把旧授权的登录写进新会话之上。
    func send(
        _ call: ApiCall,
        isValid: @escaping @Sendable () -> Bool,
        onSessionSaved: @escaping @Sendable (UInt64) -> Void,
        expected: RequestOwnership
    ) async -> ApiResult {
        guard let operation = ApiOperations.byId(call.operationId) else {
            return .localReject(reason: LocalRejectReason.invalidCall)
        }
        var options = RunOptions(epoch: expected.epoch)
        options.callValid = isValid
        options.onSessionSaved = onSessionSaved
        options.expected = expected
        return await run(call, operation, isReplay: false, options: options)
    }

    /// 在保存登录会话所用的同一同步区里执行 `body`（APP-05a 共性 24）：登录尝试的作废经它完成，保证不会插在「核对尝试仍有效」
    /// 与「写入令牌」之间。`body` 只改调用方自己的状态，不得再调用 ApiClient（锁不可重入）。
    func withLoginCommitLock<T>(_ body: () -> T) -> T {
        lock.withLock(body)
    }
}

/// `ApiClient.signOut(expectedGeneration:)` 的结果。
public enum SignOutOutcome: Sendable, Equatable {
    case signedOut
    case alreadyCleared
    case superseded
}
