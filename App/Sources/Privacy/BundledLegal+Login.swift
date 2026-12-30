import Login

extension BundledLegal {
    /// 短信、第三方和受限登录共用首启页面实际提供的两份协议。版本号独立，不读接口示例。
    static var loginVersions: LegalVersions {
        let bundle = BundledAgreements.current
        return LegalVersions(
            privacy: Int(bundle?.document(type: "privacy")?.version ?? 1),
            agreement: Int(bundle?.document(type: "agreement")?.version ?? 1)
        )
    }
}
