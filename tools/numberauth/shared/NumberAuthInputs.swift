import Foundation
import Login

/// 已核准的客户端材料。不可在构建时写入任何供应商服务端密钥。
struct NumberAuthInputs {
    let applicationInfo: String
    let versions: LegalVersions
    let agreement: URL
    let privacy: URL

    init?(applicationInfo: String, versions: LegalVersions, agreement: URL, privacy: URL) {
        guard !applicationInfo.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              versions.privacy > 0, versions.agreement > 0,
              agreement != privacy, Self.permitted(agreement), Self.permitted(privacy) else { return nil }
        self.applicationInfo = applicationInfo
        self.versions = versions
        self.agreement = agreement
        self.privacy = privacy
    }

    private static func permitted(_ address: URL) -> Bool {
        guard let url = URLComponents(url: address, resolvingAgainstBaseURL: false),
              url.scheme == "https", let host = url.host,
              ["couliapp.com", "www.couliapp.com", "h5.couliapp.com"].contains(host),
              url.user == nil, url.password == nil, url.port == nil, url.fragment == nil,
              url.query == nil, url.path.count > 1, !url.path.contains("\\"),
              !url.path.split(separator: "/").contains(where: { $0 == "." || $0 == ".." })
        else { return false }
        return true
    }
}

/// 只在本机从运营商号码、日志、错误描述等原始字典中摘取登录状态机需要的字段。
struct NumberAuthEvent: Sendable {
    let code: String
    let token: String?
    let checked: Bool?

    init(_ raw: [AnyHashable: Any]) {
        code = raw["resultCode"] as? String ?? (raw["resultCode"] as? NSNumber)?.stringValue ?? ""
        token = code == "600000" ? raw["token"] as? String : nil
        if ["700002", "700003"].contains(code),
           let value = raw["isChecked"] as? NSNumber, CFGetTypeID(value) == CFBooleanGetTypeID() {
            checked = value.boolValue
        } else {
            checked = nil
        }
    }

    var reply: [AnyHashable: Any] {
        var result: [AnyHashable: Any] = ["resultCode": code]
        if let token {
            result["token"] = token
        }
        if let checked {
            result["isChecked"] = checked
        }
        return result
    }
}
