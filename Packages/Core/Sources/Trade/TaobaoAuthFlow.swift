import CouliNetwork
import Foundation
import TradeJump

/// 一次淘宝授权（含 30104 恢复）的结局。
public enum TaobaoAuthOutcome: Sendable {
    /// bindings 返回 active。
    case bound
    /// 用户在授权页 / SDK 里取消。
    case cancelled
    /// 授权失败（BR-ID-18）：本端执行不了下发的任何方式、授权步骤失败，或 30104 之后没有可换的方式。
    case failed
    /// 请求失败（bindings、auth-url 的其它业务码、42901、5xxxx、传输失败）：调用方按码处理，不能当成用户没授权（共性第 19 条）。
    case requestFailed(ApiResult)
    /// 首次拉起前已不在前台或拉起许可已撤（D10-3930）：没拉起任何授权页 / SDK，不是授权失败；调用方清忙碌态、不提示、不自动补拉。
    case launchBlocked
    /// 已不属于当前授权（页面离开、世代变了）：什么都不做。
    case abandoned
}

/// 淘宝授权的执行与 30104 恢复（BR-ID-17 细则「凭证无效」「幂等键」、契约 30104 action；共性第 18 条）。购买流程的 AuthSheet 与授权管理页
/// 共用：
/// - 按下发的 auth_methods 取本端能执行的第一种（web_code 要有 auth_url；sdk_token 还要本次 state 的 sdk_app_key），执行后用 state + 凭证调 bindings，
///   每次绑定尝试一个新的幂等键；
/// - bindings 返回 30104：重新调 auth-url 取新的 state 与方式列表，这是一次新的绑定尝试（新 state、新凭证、新幂等键）：
///   reason=credential_invalid → 这种方式记为失效，改用新列表里下一种本端可执行、没失效过的方式；reason=method_not_allowed → 只按新下发的
///   auth_methods 执行（仍排除已失效的方式）；没有 reason（state 过期或已用）→ 按新列表重新发起；最多恢复 `maxRecoveries` 次；
/// - 其它失败原样交给调用方（`requestFailed`）。每次等待之后复核 `alive`（离开、世代变了即 `abandoned`）。
@MainActor
public final class TaobaoAuthFlow {
    public static let maxRecoveries = 3
    public static let stateOrCredential = 30104
    public static let credentialInvalid = "credential_invalid"
    public static let methodNotAllowed = "method_not_allowed"

    private let calls: TradeCalls
    private let group: String
    private let webCode: WebCodeAuthorizer
    private let baichuan: BaichuanAdapter
    private let keyGenerator: () -> String
    private let alive: @MainActor () -> Bool
    private let installed: @MainActor (String) -> String
    /// 首次拉起授权前核对（在前台且用户点【去授权】发出的许可仍有效，共性第 25、31 条；D10-3931 ①）：不满足 → `.launchBlocked`。
    /// 必传、没有缺省（D10-4000）：缺省放行会让漏传的调用方悄悄跳过核对。
    private let launchAllowed: @MainActor () -> Bool
    /// 30104 恢复要再次拉起授权时，用户点【去授权】发出的授权许可仍有效（进过后台即撤销，共性第 31 条）。
    private let relaunchAllowed: @MainActor () -> Bool
    /// 流程开始时固定的请求归属（APP-08 iOS 第五次修复 RC-06 残余）：bindings 与 30104 恢复的 auth-url 都带着它交网络层比较；
    /// `alive` 检查之后才换号的，网络层按不一致零发送。nil = 不比较。
    private let expected: RequestOwnership?
    /// 在途的淘宝授权步骤（只包授权器那一步，不含 bindings / auth-url；D10-3931 ③）。
    private var sessionTask: Task<Launch, Never>?
    private(set) var bindingInFlight = false
    private let mayRefresh: @MainActor () -> Bool

    public init(
        calls: TradeCalls,
        group: String,
        webCode: WebCodeAuthorizer,
        baichuan: BaichuanAdapter,
        keyGenerator: @escaping () -> String,
        expected: RequestOwnership? = nil,
        alive: @escaping @MainActor () -> Bool,
        installed: @escaping @MainActor (String) -> String,
        launchAllowed: @escaping @MainActor () -> Bool,
        relaunchAllowed: @escaping @MainActor () -> Bool = { true },
        mayRefresh: @escaping @MainActor () -> Bool = { true }
    ) {
        self.mayRefresh = mayRefresh
        self.launchAllowed = launchAllowed
        self.relaunchAllowed = relaunchAllowed
        self.expected = expected
        self.calls = calls
        self.group = group
        self.webCode = webCode
        self.baichuan = baichuan
        self.keyGenerator = keyGenerator
        self.alive = alive
        self.installed = installed
    }

    /// 淘宝授权会话此刻在途（等回跳；不含 bindings / auth-url）。
    public var sessionOpen: Bool {
        sessionTask != nil
    }

    /// 收掉本流程在途的淘宝授权会话（离页、作废；D10-3931 ③）：只取消自己那一步的任务，授权器据此只收这一次；在途 bindings /
    /// auth-url 不动。没有在途会话时什么都不做。调用方先作废归属（`alive` 变假）再调，流程随后按 `.abandoned` 结束。
    public func cancelSession() {
        sessionTask?.cancel()
        sessionTask = nil
    }

    /// 本端能执行的方式（按本端能力，不看下发顺序）。
    /// CT-28：本次 state 与联盟 appKey 必须成对，不能跨重试复用。只检查形态，不改写服务端原值。
    private static func identifier(_ value: Any?) -> String? {
        guard let value = TJSON.string(value), !value.isEmpty,
              value.rangeOfCharacter(from: .whitespacesAndNewlines.union(.controlCharacters)) == nil
        else { return nil }
        return value
    }

    /// 先排除缺少必需参数、设备不支持和本次已失败的方式，保持服务器指定的次序。
    public func pick(platform: String, data: TradeObject, excluded: Set<String> = []) -> String? {
        guard let state = Self.identifier(data["state"]), state.unicodeScalars.count <= 128 else { return nil }
        var supported: [String] = []
        if webCode.available, Self.identifier(data["auth_url"]) != nil {
            supported.append(AuthMethodPicker.webCode)
        }
        if baichuan.supportsSdkToken, Self.identifier(data["sdk_app_key"]) != nil {
            supported.append(AuthMethodPicker.sdkToken)
        }
        let methods = TJSON.strings(data["auth_methods"]).filter { !excluded.contains($0) }
        return AuthMethodPicker.pick(platform: platform, authMethods: methods, supported: supported)
    }

    public func run(platform: String, initial: TradeObject) async -> TaobaoAuthOutcome {
        var data = initial
        var invalid: Set<String> = []
        var recoveries = 0
        while true {
            switch await attempt(platform: platform, data: data, invalid: invalid, recovering: recoveries > 0) {
            case let .done(outcome):
                return outcome
            case let .recover(method, credentialInvalid):
                // 30104：重新取授权上下文，一次新的绑定尝试（BR-ID-17 细则、契约 30104 action）
                recoveries += 1
                if recoveries > Self.maxRecoveries {
                    return .failed
                }
                if credentialInvalid {
                    invalid.insert(method)
                }
                // 已送达的凭证仍可完成本次绑定。旧购买失效后不再申请下一次授权。
                guard mayRefresh() else { return .abandoned }
                let refreshed = await authUrl(platform: platform)
                guard alive() else { return .abandoned }
                guard case let .success(next, _, _) = refreshed, let object = TJSON.parse(next) else {
                    return .requestFailed(refreshed)
                }
                data = object
            }
        }
    }

    private enum Attempt {
        case done(TaobaoAuthOutcome)
        /// bindings 返回 30104：换授权上下文重来（`credentialInvalid` 时这种方式记为失效）。
        case recover(method: String, credentialInvalid: Bool)
    }

    /// 一次授权步骤：走了授权（含拉起前任务已被取消，按 `.cancelled`），或没拉起。
    private enum Launch {
        case step(AuthStepResult)
        /// 拉起前许可不满足，没拉起。
        case notPermitted
        /// 拉起前已不属于当前授权，没拉起（不是许可原因，D10-4007）。
        case gone
    }

    /// 一次绑定尝试：按方式授权 → bindings。
    private func attempt(
        platform: String, data: TradeObject, invalid: Set<String>, recovering: Bool
    ) async -> Attempt {
        guard alive() else { return .done(.abandoned) }
        guard let method = pick(platform: platform, data: data, excluded: invalid),
              let state = TJSON.string(data["state"])
        else { return .done(.failed) }
        let key = method == AuthMethodPicker.sdkToken ? "sdk_app_key" : "auth_url"
        guard let input = Self.identifier(data[key]) else { return .done(.failed) }
        let launch = await authorize(method, input: input, state: state, recovering: recovering)
        guard !Task.isCancelled, alive() else { return .done(.abandoned) }
        guard case let .step(step) = launch else { return .done(Self.unlaunched(launch, recovering: recovering)) }
        let credential: AuthCredential
        switch step {
        case let .credential(value): credential = value
        case .cancelled: return .done(.cancelled)
        case .failed: return .done(.failed)
        }
        let result = await bind(platform: platform, state: state, credential: credential)
        guard !Task.isCancelled, alive() else { return .done(.abandoned) }
        return Self.boundResult(result, method: method)
    }

    private static func boundResult(_ result: ApiResult, method: String) -> Attempt {
        if case let .success(body, _, _) = result {
            return .done(TJSON.string(TJSON.parse(body)?["status"]) == TradeConstants.active ? .bound : .failed)
        }
        guard case let .failure(code, _, failData, _, _, _) = result, code == Self.stateOrCredential else {
            return .done(.requestFailed(result))
        }
        let reason = TJSON.string(TJSON.parse(failData)?["reason"])
        return .recover(method: method, credentialInvalid: reason == Self.credentialInvalid)
    }

    /// 没拉起的结局：已不属于当前授权 → `.abandoned`；许可不满足时首次与「30104 之后再次拉起」分开——后者许可已撤销（进过后台）就不自动
    /// 再拉起，按授权失败交用户重试（共性第 31 条）。
    private static func unlaunched(_ launch: Launch, recovering: Bool) -> TaobaoAuthOutcome {
        if case .gone = launch {
            return .abandoned
        }
        return recovering ? .failed : .launchBlocked
    }

    /// 拉起许可（首次 / 30104 之后再次拉起各核各的）。
    private func permitted(recovering: Bool) -> Bool {
        recovering ? relaunchAllowed() : launchAllowed()
    }

    /// 两种授权都在自己的会话任务中复核拉起许可。离页、撤回或换号只取消自己的那一次。
    private func authorize(_ method: String, input: String, state: String, recovering: Bool) async -> Launch {
        let task = Task { @MainActor () -> Launch in
            guard !Task.isCancelled else { return .step(.cancelled) }
            guard alive() else { return .gone }
            guard permitted(recovering: recovering) else { return .notPermitted }
            let step: AuthStepResult = if method == AuthMethodPicker.webCode {
                await webCode.authorize(authUrl: input, state: state)
            } else {
                await authorizeSDK(appKey: input)
            }
            return .step(Task.isCancelled ? .cancelled : step)
        }
        sessionTask = task
        let result = await withTaskCancellationHandler {
            await task.value
        } onCancel: {
            task.cancel()
        }
        if sessionTask == task {
            sessionTask = nil
        }
        return result
    }

    private func authorizeSDK(appKey: String) async -> AuthStepResult {
        guard baichuan.supportsSdkToken else { return .failed }
        switch await baichuan.authorize(appKey: appKey) {
        case let .token(token, expiresIn):
            guard Self.identifier(token) != nil, token.unicodeScalars.count <= 4096,
                  expiresIn > 0 else { return .failed }
            return .credential(.sdkToken(accessToken: token, expiresIn: expiresIn))
        case .cancelled: return .cancelled
        case .failed: return .failed
        }
    }

    /// bindings：每次绑定尝试一个新的幂等键（BR-ID-17 细则「幂等键」）。
    private func bind(platform: String, state: String, credential: AuthCredential) async -> ApiResult {
        bindingInFlight = true
        defer { bindingInFlight = false }
        let call = ApiCall(
            operationId: TradeOperations.bindUnion, pathParams: ["platform": platform],
            body: bindBody(state: state, credential: credential), idempotencyKey: keyGenerator()
        )
        return await calls.send(call, group: group, expected: expected)
    }

    /// auth-url：重新取 state 与方式列表。
    public func authUrl(platform: String) async -> ApiResult {
        let call = ApiCall(
            operationId: TradeOperations.getUnionAuthUrl, pathParams: ["platform": platform],
            query: "installed=" + installed(platform)
        )
        return await calls.send(call, group: group, expected: expected)
    }
}
