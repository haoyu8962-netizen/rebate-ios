/// 本次提供给用户阅读的两个独立版本。两个都要满足已保存的下限，禁止以旧文件覆盖较新的同意。
public struct ConsentVersions: Sendable, Equatable {
    public let privacy: String
    public let agreement: String

    public init(privacy: Int, agreement: Int) {
        self.privacy = String(privacy)
        self.agreement = String(agreement)
    }

    func covers(privacy: String?, agreement: String?) -> Bool {
        guard let policy = Int32(self.privacy), let terms = Int32(self.agreement), policy > 0, terms > 0 else {
            return false
        }
        let requiredPolicy = privacy.flatMap(PrivacyGate.policyVersion) ?? 0
        let requiredTerms = agreement.flatMap(PrivacyGate.policyVersion) ?? 0
        return policy >= requiredPolicy && terms >= requiredTerms
    }
}
