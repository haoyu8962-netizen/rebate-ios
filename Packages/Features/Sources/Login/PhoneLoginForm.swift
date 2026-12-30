import CouliNetwork
import Foundation

extension LegalVersions {
    var validForCarrier: Bool {
        let range = 1...Int(Int32.max)
        return range.contains(privacy) && range.contains(agreement)
    }
}

extension LoginOutcome {
    static let useSMS = "use_sms"
}

/// 两种手机号登录共用回包、保存和新号引导。两个请求的凭据互斥。
enum PhoneLoginForm: CustomStringConvertible, CustomDebugStringConvertible {
    case sms(phone: String, code: String, consent: Int64, restricted: Bool)
    case carrier(token: String, consent: Int64, versions: LegalVersions)

    var isCarrier: Bool {
        if case .carrier = self {
            return true
        }
        return false
    }

    var restricted: Bool {
        if case let .sms(_, _, _, restricted) = self {
            return restricted
        }
        return false
    }

    var operation: String {
        isCarrier ? ApiClient.carrierLoginOperation : LoginErrorMapper.loginBySms
    }

    var method: String {
        isCarrier ? "carrier_one_tap" : "sms"
    }

    var description: String {
        "\(method)(<redacted>)"
    }

    var debugDescription: String {
        description
    }

    @MainActor
    func fields(legal: LegalVersions) -> [String: Any]? {
        if case let .carrier(_, _, displayed) = self, displayed != legal {
            return nil
        }
        var result: [String: Any] = [
            "legal_versions": ["privacy": legal.privacy, "agreement": legal.agreement],
        ]
        switch self {
        case let .sms(phone, code, consent, _):
            result["phone"] = phone
            result["code"] = code
            result["consent_at"] = LoginService.isoTime(consent)
        case let .carrier(token, consent, _):
            result["provider"] = "carrier"
            result["token"] = token
            result["consent_at"] = LoginService.isoTime(consent)
        }
        return result
    }

    func returnsToSMS(code: Int) -> Bool {
        isCarrier && (code == 20004 || code == 50305)
    }

    @MainActor
    func keepInvite(after result: ApiResult) -> Bool {
        !isCarrier && LoginService.codeRejected(result)
    }
}

/// 一键登录授权页交回的一次性结果。只接收运营商令牌和用户勾选当前协议的记录，不接收手机号。
@MainActor
public final class CarrierAuthorization: CustomStringConvertible, CustomDebugStringConvertible {
    private var token: String?
    private let versions: LegalVersions
    private let agreedAt: Int64

    public init?(token: String, versions: LegalVersions, agreedAt: Int64?) {
        guard let agreedAt, (1...253_402_300_799_999).contains(agreedAt), versions.validForCarrier, !token.isEmpty,
              token.utf8.count <= 4096,
              token.rangeOfCharacter(from: .whitespacesAndNewlines) == nil,
              token.rangeOfCharacter(from: .controlCharacters) == nil else { return nil }
        self.token = token
        self.versions = versions
        self.agreedAt = agreedAt
    }

    public nonisolated var description: String {
        "CarrierAuthorization(<redacted>)"
    }

    public nonisolated var debugDescription: String {
        description
    }

    func consume(for current: LegalVersions) -> PhoneLoginForm? {
        defer { token = nil }
        guard versions == current, let token else { return nil }
        return .carrier(token: token, consent: agreedAt, versions: versions)
    }
}
