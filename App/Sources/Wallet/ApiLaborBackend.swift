import CouliNetwork
import Foundation
import WalletCore

/// 劳务协议的契约实现（BR-WDR-31；与 Android RemoteLaborBackend 同口径）：正文由服务端按后台配置的当前版本下发，App 不内置。经 `WalletApi`
/// （生产为 ApiClient：签名、登录态、版本门槛、42901 闸门都在网络层）发
/// - 读取：GET /v1/me/labor-agreement（getLaborAgreement）；
/// - 签署：POST /v1/me/labor-agreement/sign（signLaborAgreement）{version: 整数, text_sha256, agreed: true}，带幂等键。
///
/// 契约与 `LaborAgreementController` 的差异在这里转换（控制器不改）：契约 version 是整数 → 交给控制器的是版本文字；契约只给全文地址
/// text_url → 经 `fetcher` 取一次全文、核对摘要后放进 data.text。签署时版本还原成整数，text_sha256 原样回传。
/// 取不到全文、摘要不符或 data 不合契约：按加载失败，不进可签状态（没核对过的内容一律不交给控制器）。错误码（30304、10403、10004、20001、10405 等）原样交回。本文件不打印任何内容。
///
/// 幂等键只在内存保留一把：同一身份、同版本、同摘要的签署在结果未知（断连）后重试沿用原键；成功、内容变化、换身份用新键。
final class ApiLaborBackend: LaborBackend, @unchecked Sendable {
    static let currentOperation = "getLaborAgreement"
    static let signOperation = "signLaborAgreement"
    static let textUnavailable = "labor_text_unavailable"

    private struct HeldKey {
        let owner: RequestOwnership?
        let version: Int
        let sha256: String
        let key: String
        /// 这把键出现过结果未知（断连、超时）。
        var unknown = false

        func matches(_ owner: RequestOwnership?, _ version: Int, _ sha256: String) -> Bool {
            owner != nil && owner == self.owner && version == self.version && sha256 == self.sha256
        }
    }

    private let api: WalletApi
    private let readGate: RetryAfterGate
    private let signGate: RetryAfterGate
    /// 取全文并核对摘要（测试换传输层；生产用缺省配置）。
    let fetcher: LaborTextFetcher
    private let newKey: @Sendable () -> String
    private let lock = NSLock()
    private var held: HeldKey?

    init(
        api: WalletApi, readGate: RetryAfterGate, signGate: RetryAfterGate,
        fetcher: LaborTextFetcher = LaborTextFetcher(),
        newKey: @escaping @Sendable () -> String = { UUID().uuidString.lowercased() }
    ) {
        self.api = api
        self.readGate = readGate
        self.signGate = signGate
        self.fetcher = fetcher
        self.newKey = newKey
    }

    func current(owner: RequestOwnership?) async -> ApiResult {
        let result = await api.send(
            ApiCall(operationId: Self.currentOperation), isValid: { true }, sendAllowed: readGate.probe().allowed,
            expected: owner
        )
        guard case let .success(raw, traceId, key) = result else { return result }
        // 坏数据（缺字段、类型不对）：去掉 data 再交回，控制器按「code=0 却解析不了」显示加载失败。原始 data 不能交回：
        // 里面若碰巧带着文字版本与正文，会被当成已核对的协议
        let unreadable = ApiResult.success(data: nil, traceId: traceId, idempotencyKey: key)
        guard let raw, let agreement = try? JSONDecoder().decode(LaborAgreementData.self, from: raw),
              agreement.valid else {
            return unreadable
        }
        // 不用再签：不取全文（全文服务出故障也不挡用户回提现页）
        guard agreement.needSign else {
            return .success(data: Data("{\"need_sign\":false}".utf8), traceId: traceId, idempotencyKey: key)
        }
        guard let text = await fetcher.fetch(agreement.textUrl, expectedSha256: agreement.textSha256) else {
            return .localReject(reason: Self.textUnavailable)
        }
        var adapted: [String: Any] = [
            "version": String(agreement.version), "text": text, "text_sha256": agreement.textSha256,
            "need_sign": true,
        ]
        // 只有签过更低的版本才算「协议已更新」
        if let signed = agreement.signedVersion, signed < agreement.version {
            adapted["signed_version"] = String(signed)
        }
        guard let data = try? JSONSerialization.data(withJSONObject: adapted) else { return unreadable }
        return .success(data: data, traceId: traceId, idempotencyKey: key)
    }

    func sign(version: String, textSha256: String, owner: RequestOwnership?) async -> ApiResult {
        let body: [String: Any]? = Int(version).map { ["version": $0, "text_sha256": textSha256, "agreed": true] }
        guard let number = Int(version), let body,
              let data = try? JSONSerialization.data(withJSONObject: body, options: [.sortedKeys]),
              let json = String(bytes: data, encoding: .utf8)
        else { return .localReject(reason: LocalRejectReason.invalidCall) }
        let key = signingKey(owner: owner, version: number, sha256: textSha256)
        let result = await api.send(
            ApiCall(operationId: Self.signOperation, body: json, idempotencyKey: key), isValid: { true },
            sendAllowed: signGate.probe().allowed, expected: owner
        )
        settle(result, key: key)
        return result
    }

    private func signingKey(owner: RequestOwnership?, version: Int, sha256: String) -> String {
        lock.withLock {
            if let held, held.matches(owner, version, sha256) {
                return held.key
            }
            let key = newKey()
            held = HeldKey(owner: owner, version: version, sha256: sha256, key: key)
            return key
        }
    }

    /// 一次签署结果之后键的去留（与实名同一口径）：断连记下「出现过结果未知」并保留；没发出、前置码与 40901 保留；出现过结果未知时
    /// 10405 / 42901 / 5xxxx 也保留；其余（成功、10004、20001 等）结束，下次用新键。
    private func settle(_ result: ApiResult, key: String) {
        lock.withLock {
            guard var current = held, current.key == key else { return }
            switch result {
            case .transportFailure:
                current.unknown = true
                held = current
            case .localReject, .sessionCleared:
                break
            case let .failure(code, _, _, _, _, _):
                let retryable = [10001, 10005, 40901].contains(code)
                let unsettled = current.unknown && (code == 10405 || code == 42901 || code / 10000 == 5)
                if !retryable, !unsettled {
                    held = nil
                }
            default:
                held = nil
            }
        }
    }
}

/// GET /v1/me/labor-agreement 的 data（LaborAgreement；只取本页用到的字段）。
private struct LaborAgreementData: Decodable {
    let version: Int
    let textUrl: String
    let textSha256: String
    let needSign: Bool
    /// 最近一次签署的版本；从没签过为 nil。
    let signedVersion: Int?

    enum CodingKeys: String, CodingKey {
        case version
        case textUrl = "text_url"
        case textSha256 = "text_sha256"
        case needSign = "need_sign"
        case signedVersion = "signed_version"
    }

    var valid: Bool {
        version >= 1 && !textUrl.isEmpty
            && textSha256.range(of: "^[0-9a-f]{64}$", options: .regularExpression) != nil
    }
}
