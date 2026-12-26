/// 本机隐私决定的持久化（字段名照向量测试的接线约定）。生产实现见 `UserDefaultsPrivacyStore`。
public protocol PrivacyStore: AnyObject {
    /// not_decided / consented / basic_mode。
    var decisionRaw: String { get set }
    /// 与隐私政策分开升级的用户协议。本地历史同意没有该字段。
    var consentedAgreementVersion: String? { get }
    var consentedVersion: String? { get set }
    /// 同意的点击时间（毫秒）。
    var consentedAtMillis: Int64? { get set }
    /// 用户真实点击同意后等候设备注册。旧版本没有此字段的记录不补造同意。
    var firstLaunchPending: Bool { get set }
    var basicMode: Bool { get set }
    /// 撤回同意的本地清理尚未完成（BR-ID-13）。冷启动时只要它在就强制按基本模式处理；清理成功只删它。
    var withdrawalCleanupPending: Bool { get }
    /// 记录同意（结论、版本、点击时间、清基本模式标记）——生产存储一次写入。
    func commitConsent(version: String, atMillis: Int64)
    func commitConsent(version: String, agreement: String?, atMillis: Int64, pending: Bool)
    /// 进入基本模式（结论 + 基本模式标记）——生产存储一次写入。
    func commitBasicMode()
    /// 撤回同意：基本模式、清除同意记录、置待清理标记，三者在同一次持久化写入里完成（第 2 轮评审，三端统一）。
    func commitWithdrawal()
    /// 清理成功：只删待清理标记。
    func clearWithdrawalPending()
    /// 撤回同意的合并写入，并确认已落盘（读回核对）。返回 false = 写入失败：调用方不得吞掉，须在内存里立即按基本模式
    /// 处理、不放行，并持续重试写入（F-ALL-05）。
    func commitWithdrawalVerified() -> Bool
}

/// 默认实现（只有四个字段的简单存储，如向量测试的内存存储）：逐字段写，不支持待清理标记。
/// 生产存储 `UserDefaultsPrivacyStore` 全部覆盖为单次写入。
public extension PrivacyStore {
    var consentedAgreementVersion: String? {
        nil
    }

    func commitConsent(version: String, agreement _: String?, atMillis: Int64, pending: Bool) {
        commitConsent(version: version, atMillis: atMillis)
        if !pending {
            firstLaunchPending = false
        }
    }

    var withdrawalCleanupPending: Bool {
        false
    }

    func commitConsent(version: String, atMillis: Int64) {
        decisionRaw = PrivacyDecision.consented.rawValue
        consentedVersion = version
        consentedAtMillis = atMillis
        firstLaunchPending = true
        basicMode = false
    }

    func commitBasicMode() {
        decisionRaw = PrivacyDecision.basicMode.rawValue
        firstLaunchPending = false
        basicMode = true
    }

    func commitWithdrawal() {
        consentedVersion = nil
        consentedAtMillis = nil
        commitBasicMode()
    }

    func clearWithdrawalPending() {}

    func commitWithdrawalVerified() -> Bool {
        commitWithdrawal()
        return true
    }
}
