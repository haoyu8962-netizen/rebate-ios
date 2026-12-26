import ClientCore
import Clipboard
import Config
import Foundation
import Privacy
import SecureStore
import UIKit

/// 系统剪贴板（brief §3 iOS）：自动识别只用 changeCount 与 detectPatterns（probableWebURL、links）判断有没有链接，不调 detectValues、
/// 不读 `.string`，所以不会出现系统「允许粘贴」弹窗；正文只经用户点击的系统粘贴控件（UIPasteControl）交给 App。写入只经
/// `ClipboardWriter`（先记 hash）。桥 `clipboard.read`（H5 用户手势的程序化读取）不在这里，行为不变。
@MainActor
final class UIKitSystemClipboard: SystemClipboard {
    /// 本进程里经 App 写系统剪贴板的次数（诊断与测试：识别、提示、上传、绑定的前后都应为 0）。
    private(set) var writeCount = 0

    var changeCount: Int {
        UIPasteboard.general.changeCount
    }

    func detectLink(_ completion: @escaping @MainActor (Bool) -> Void) {
        let patterns: Set<PartialKeyPath<UIPasteboard.DetectedValues>> = [\.probableWebURL, \.links]
        // 系统在后台队列回调：显式 @Sendable，不继承本类的主线程隔离
        UIPasteboard.general.detectPatterns(for: patterns) { @Sendable result in
            let hit = (try? result.get()).map { !$0.isEmpty } ?? false
            Task { @MainActor in completion(hit) }
        }
    }

    func write(_ text: String) {
        writeCount += 1
        UIPasteboard.general.string = text
    }
}

/// 仅在完整模式首次需要记指纹时才创建。与账号令牌分开，不通过文件、备份或变更通知传递。
struct KeychainClipboardSalt: ClipboardSaltStore {
    private let secure: any SecureKeyValueStore
    private let account = "clipboard.fingerprint.salt.v1"

    init(secure: any SecureKeyValueStore = KeychainStore()) {
        self.secure = secure
    }

    func loadSalt() throws -> Data? {
        try secure.data(forAccount: account)
    }

    func saveSalt(_ data: Data) throws {
        try secure.set(data, forAccount: account)
    }

    func eraseSalt() throws {
        try secure.remove(account: account)
    }
}

/// 剪贴板的本机记录（自写 hash、提示过的 hash 与时间、iOS 最近判定过与最近自写后的 changeCount 及各自的开机标识；不存原文）：Application Support 下一个小文件，
/// 设备级（登录、退出、换账号、切换环境都不清）。写入经原子替换，失败抛错（共性第 14、23、25 条：确认落盘才算成功）。
final class ClipboardFileStore: ClipboardHashStore, @unchecked Sendable {
    static let fileName = "clipboard-records.json"

    private let file: ClientFile
    private let excludedFromBackup: Bool
    private let lock = NSLock()

    /// `excludedFromBackup`：只有剪贴板记录文件不进备份（D10-1756）；开关文件 `clipboard-switch.json` 要随备份带走（关闭态本机保留），传 false。
    let clipboardSalt: any ClipboardSaltStore

    init(file: ClientFile = ClientFile(name: ClipboardFileStore.fileName), excludedFromBackup: Bool = true,
         clipboardSalt: any ClipboardSaltStore = MemoryClipboardSaltStore()) {
        self.clipboardSalt = clipboardSalt
        self.file = file
        self.excludedFromBackup = excludedFromBackup
    }

    func read(_ key: String) -> String? {
        lock.withLock { load()[key] }
    }

    func write(_ key: String, _ value: String?) throws {
        try lock.withLock {
            var all = load()
            all[key] = value
            if all.isEmpty {
                try file.write(nil)
                return
            }
            let data = try JSONSerialization.data(withJSONObject: all, options: [.sortedKeys])
            try file.write(String(bytes: data, encoding: .utf8) ?? "{}")
            if excludedFromBackup {
                excludeFromBackup()
            }
        }
    }

    /// 撤回同意：整个文件删除（失败抛错）。
    func clear() throws {
        try lock.withLock { try file.write(nil) }
    }

    /// 不进 iCloud / 电脑备份（D10-1756，做法同订单 OrderPageStateFile、钱包 WalletStaleCache）：原子替换后是新文件，每次写完都重设；
    /// 设属性失败不影响写入成功。
    private func excludeFromBackup() {
        var target = file.url
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try? target.setResourceValues(values)
    }

    private func load() -> [String: String] {
        guard let text = try? file.read(), let data = text.data(using: .utf8),
              let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: String]
        else { return [:] }
        return object
    }
}

#if DEBUG
extension ClipboardFileStore {
    /// UI 测试输入 `-CouliClipboardSelfWrittenReset 1`（D10-1746 ②）：在 AppClipboard 组装之前清掉 App 自写账本（ClipboardWriteLedger 的
    /// `self_written`、`self_written_change` 及其开机标识 `self_written_change_boot`），提示过的记录、ios_change_seen 等其他记录不动。
    /// Release 不编译。
    static let debugSelfWrittenResetArgument = "CouliClipboardSelfWrittenReset"

    func debugResetSelfWrittenIfRequested(_ defaults: UserDefaults = .standard) {
        guard defaults.bool(forKey: Self.debugSelfWrittenResetArgument) else { return }
        try? ClipboardWriteLedger(store: self).clear()
    }
}
#endif

/// 撤回同意的清理项：删除剪贴板 hash 记录（APP-03b 第 11 条思路、brief §0）。只登记在撤回同意的注册表（切换环境不清：记录是设备级）。
/// 删除失败抛错，撤回清理据此保留「待清理」标记并在冷启动、读凭据前重试（共性第 14 条）。在启动对账之前登记（CouliApp.init）。
@MainActor
final class ClipboardRecordsCleaner: EnvironmentSwitchCleaning {
    static let name = "Clipboard.records"
    let cleanerName = ClipboardRecordsCleaner.name
    let store: ClipboardFileStore
    /// 清理后的通知（AppClipboard 作废内存里的提示与请求）。
    var onCleared: (@MainActor () -> Void)?

    init(store: ClipboardFileStore) {
        self.store = store
    }

    func cleanForEnvironmentSwitch() throws {
        defer { onCleared?() }
        var failure: Error?
        do { try store.clipboardSalt.eraseSalt() } catch { failure = error }
        do { try store.clear() } catch { failure = error }
        if let failure {
            throw failure
        }
    }

    static let shared = ClipboardRecordsCleaner(store: ClipboardFileStore(clipboardSalt: KeychainClipboardSalt()))

    /// 登记进撤回同意的注册表（已登记过就不重复）。
    static func register(_ cleaner: ClipboardRecordsCleaner = shared,
                         withdrawal: EnvironmentSwitchCleanerRegistry = PrivacyWithdrawalCleanup.registry) {
        guard !withdrawal.registeredNames.contains(name) else { return }
        withdrawal.register(cleaner)
    }
}

/// 本机开关「打开 App 自动识别剪贴板」的生产存储（FU-X-CLIP-DEFAULT-ON；BR-ID-16 2026-10-30「关闭态本机保留」）：Application Support 下
/// 单独的小文件 `clipboard-switch.json`，**不是** `clipboard-records.json`——撤回同意的清理项（ClipboardRecordsCleaner）会删记录文件，而关闭态
/// 必须跨撤回保留。不登记任何清理注册表：登录、退出、切换账号、切换环境、撤回同意都不清（设备级用户设置）。
extension ClipboardAutoSwitch {
    static let liveFileName = "clipboard-switch.json"

    /// 开关文件随备份带走（不设 isExcludedFromBackup；D10-1756 只排除记录文件）。`baseDirectory` 只给测试用。
    static func liveStore(baseDirectory: URL? = nil) -> ClipboardFileStore {
        ClipboardFileStore(
            file: ClientFile(name: liveFileName, baseDirectory: baseDirectory),
            excludedFromBackup: false
        )
    }

    /// 生产实例：每次调用都从同一个本机文件读（重启即重新读）。
    static func makeLive() -> ClipboardAutoSwitch {
        ClipboardAutoSwitch(store: liveStore())
    }

    #if DEBUG
    /// UI 测试输入 `-CouliClipboardSwitchReset 1`：在 AppClipboard 组装之前把本机开关清回「从未选择」。Release 不编译。
    static let debugResetArgument = "CouliClipboardSwitchReset"

    static func debugResetIfRequested(_ defaults: UserDefaults = .standard) {
        guard defaults.bool(forKey: debugResetArgument) else { return }
        try? liveStore().write(key, nil)
    }
    #endif
}
