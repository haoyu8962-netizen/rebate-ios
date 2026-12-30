import Foundation

// N-22（D10-2539）：ConfigStore 的「上次可用白名单」与 LKG 文件格式（从 ConfigStore.swift 拆出，file_length）。
// 验签本身在 BridgeHost 的 BridgeOriginsVerifier，由 App 经 `verifyBridgeOrigins` 闭包注入（ClientCore 不依赖 BridgeHost）。

public extension ConfigStore {
    /// 可信 H5 源（N-22）：上次可用（验签通过）的 bridge_origins 白名单的 origins；没有为 `[]`。
    /// - 200 新配置：用当前上次可用的 version 验新文档，通过才替换；不通过保留原值（失败值不写成上次可用，AC-S1-180 ②）。
    /// - 冷启动：上次可用的签名原文及 LKG 文档均按当前环境、公钥复验，不使用落盘的明文版本和域名。
    /// - 304、拉取失败：不变（不重新验签）；切换环境：清空。包内默认配置不验（占位 jws 必然验不过）→ 空。
    /// 变化随生效文档的变化经 `observe` 通知。
    var trustedOrigins: [String] {
        lastGoodOrigins?.origins ?? []
    }

    /// 上次可用白名单的 version（下一份文档的回退基准）；没有为 nil。
    var trustedOriginsVersion: Int? {
        lastGoodOrigins?.version
    }
}

/// 明文字段仅用于兼容旧版本。当前版本只接受验签器从签名原文还原的内容。
struct BridgeOriginsLastGood {
    let version: Int
    let origins: [String]
    let jws: String

    var object: [String: Any] {
        ["version": version, "origins": origins, "jws": jws]
    }

    static func signedValue(_ document: ConfigDocument) -> String? {
        (document.object["bridge_origins"] as? [String: Any])?["jws"] as? String
    }

    /// 新文档可能只有其他配置生效，可信来源仍沿用上次验证成功的一份。
    /// 先还原已签名的版本基准，再按线上更新规则验不同的文档，避免离线时版本倒退。
    static func restore(_ saved: Any?, document: ConfigDocument,
                        verify: (ConfigDocument, Int?) -> BridgeOriginsLastGood?) -> BridgeOriginsLastGood? {
        guard let jws = (saved as? [String: Any])?["jws"] as? String, !jws.isEmpty,
              jws != signedValue(document) else {
            return verify(document, nil)
        }
        let previous = ConfigDocument(object: ["bridge_origins": ["jws": jws]])
        let baseline = verify(previous, nil)
        return verify(document, baseline?.version) ?? baseline
    }
}

/// LKG 文件：最近一次成功的 data、它的 ETag、保存时刻、上一次成功的完整 link_patterns 与上次可用的 bridge_origins 白名单。
/// 不含任何凭据（CSB-05、CSB-06）。
struct LKGFile {
    static let version = 1

    let document: ConfigDocument
    let etag: String?
    let savedAt: Int64
    let lastGoodPatterns: [String: Any]?
    let lastGoodOrigins: BridgeOriginsLastGood?

    func encode() -> String? {
        var object: [String: Any] = ["v": Self.version, "data": document.object, "saved_at": savedAt]
        if let etag {
            object["etag"] = etag
        }
        if let lastGoodPatterns {
            object["link_patterns_last_good"] = lastGoodPatterns
        }
        if let lastGoodOrigins {
            object["bridge_origins_last_good"] = lastGoodOrigins.object
        }
        return ConfigDocument.encode(object)
    }

    static func decode(_ text: String?, verify: (ConfigDocument, Int?) -> BridgeOriginsLastGood?) -> LKGFile? {
        guard let root = ConfigDocument.parse(text),
              root.object["v"] as? Int == version,
              let data = root.object["data"] as? [String: Any]
        else {
            return nil
        }
        let document = ConfigDocument(object: data)
        return LKGFile(
            document: document,
            etag: root.object["etag"] as? String,
            savedAt: ConfigFreshness.positiveInteger(root.object["saved_at"]) ?? 0,
            lastGoodPatterns: root.object["link_patterns_last_good"].flatMap(ConfigResolver.completePatterns),
            lastGoodOrigins: BridgeOriginsLastGood.restore(
                root.object["bridge_origins_last_good"], document: document, verify: verify
            )
        )
    }
}
