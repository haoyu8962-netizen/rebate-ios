import Foundation

/// 本机 hash 记录的存储端口（只存 hash、时间与 iOS changeCount，不存原文；BR-ID-16「本机只存 hash」）。生产为 App 的文件存储，测试用内存。
/// 读失败或内容损坏按空处理（只会多出一次提示，不会多上传：手动粘贴仍要用户点击）；写必须确认落盘，失败抛错（共性第 14、23、25 条）。
public protocol ClipboardHashStore: AnyObject {
    var clipboardSalt: any ClipboardSaltStore { get }
    func read(_ key: String) -> String?
    /// value 为 nil 删除。没有确认落盘就抛错。
    func write(_ key: String, _ value: String?) throws
}

/// 内存实现（测试与没有持久化时）。`failWrites` 模拟存储故障（测试用）。
public final class MemoryClipboardHashStore: ClipboardHashStore, @unchecked Sendable {
    private let lock = NSLock()
    private var values: [String: String] = [:]
    public var failWrites = false
    public let clipboardSalt: any ClipboardSaltStore

    public convenience init() {
        self.init(clipboardSalt: MemoryClipboardSaltStore())
    }

    public init(clipboardSalt: any ClipboardSaltStore) {
        self.clipboardSalt = clipboardSalt
    }

    public func read(_ key: String) -> String? {
        lock.withLock { values[key] }
    }

    public func write(_ key: String, _ value: String?) throws {
        try lock.withLock {
            if failWrites {
                throw ClipboardStoreError.writeFailed
            }
            values[key] = value
        }
    }
}

public enum ClipboardStoreError: Error, Equatable {
    case writeFailed
}

/// App 自己写入剪贴板的内容（F-CLIP-02；brief §2.3）：桥 clipboard.write、复制口令 copy_tpwd、各原生复制按钮都经同一个写入口
/// （`ClipboardWriter`），写入前先 `record`。保留最近 `capacity` 条 hash（重复写入同一内容移到最新），
/// 只对自动任务排除（商品与邀请）；手动粘贴不读（BR-ID-16 细则「去重与自写排除只对自动任务」）。
/// iOS 另记最近一次写入后的 changeCount（brief §3 第一道），连同本次开机标识（`ClipboardBootScopedRecord`，D10-1753 ①）：
/// 只作「可以不探测」的提示，换了开机或拿不准就照常识别，读到正文后按 hash 排除（hash 是最终判据，D10-1753 ②）。
/// 撤回同意时 `clear`。三端同名。
public struct ClipboardWriteLedger {
    public static let defaultCapacity = 10
    static let hashKey = "self_written"
    static let changeKey = "self_written_change"
    private static let separator: Character = ","

    private let capacity: Int
    private let hash: (String, Bool) -> String?
    private let store: ClipboardHashStore
    private let changes: ClipboardBootScopedRecord

    public init(
        capacity: Int = defaultCapacity,
        hash: ((String) -> String)? = nil,
        store: ClipboardHashStore = MemoryClipboardHashStore(),
        fingerprints: ClipboardFingerprints? = nil,
        boot: @escaping () -> String? = { ClipboardBoot.current }
    ) {
        self.capacity = max(0, capacity)
        if let hash {
            self.hash = { value, _ in hash(value) }
        } else {
            let resolver = fingerprints ?? ClipboardFingerprints(store: store)
            self.hash = { value, create in resolver.digest(value, create: create) }
        }
        self.store = store
        changes = ClipboardBootScopedRecord(key: Self.changeKey, store: store, boot: boot)
    }

    /// 记下一段自写内容的 hash；返回是否确认落盘（没落盘时调用方不得写系统剪贴板，共性第 23、25 条）。
    @discardableResult
    public func record(_ text: String) -> Bool {
        guard let value = hash(text, true) else { return false }
        let next = Array((hashes().filter { $0 != value } + [value]).suffix(capacity))
        return (try? store.write(Self.hashKey, next.joined(separator: String(Self.separator)))) != nil
    }

    public func contains(_ text: String) -> Bool {
        guard let value = hash(text, false) else { return false }
        return hashes().contains(value)
    }

    /// 最近 capacity 条（旧的在前）。
    public func hashes() -> [String] {
        Array(list(Self.hashKey).suffix(capacity))
    }

    /// iOS：自写之后系统剪贴板的 changeCount。只留最近一次写入的那一个（同一次开机内计数只增不减，更早的计数不可能再等于当前值），
    /// 连同本次开机标识；取不到开机标识时只放内存。
    @discardableResult
    public func recordChangeCount(_ count: Int) -> Bool {
        changes.write(String(count))
    }

    /// 当前 changeCount 是不是本 App 最近一次写入后、在本次开机内记下的那个计数（D10-1753 ②）。开机标识不同、旧格式记录（没有开机标识）、
    /// 不是最近一次写入的计数都返回 false——调用方照常识别，读到正文后再按 hash 排除。
    public func containsChangeCount(_ count: Int) -> Bool {
        changes.read() == String(count)
    }

    /// 撤回同意：删除自写记录（hash、changeCount 与其开机标识；失败抛错，清理器据此保留待清理标记）。
    public func clear() throws {
        try store.write(Self.hashKey, nil)
        try changes.clear()
    }

    private func list(_ key: String) -> [String] {
        (store.read(key) ?? "").split(separator: Self.separator).map(String.init).filter { !$0.isEmpty }
    }
}

/// 出过提示条的内容（G08）：出了提示条就记录（点了或关了都算），同一 hash 严格小于 24 小时不再提示。只存 hash 与时间；时钟可注入。
/// 只按 24 小时到期清理，不设条数上限（共性第 7 条：容量淘汰会让仍在 24 小时内的内容再次提示）。撤回同意时 `clear`。三端同名。
public final class PromptHistory {
    /// 邀请提示只在实际出提示时记一次，与商品分类历史各自到期。
    public enum Category: String {
        case product = "prompted"
        case invite = "invite_prompted"
    }

    private let key: String
    private let clock: () -> Int64
    private let store: ClipboardHashStore

    public init(clock: @escaping () -> Int64, store: ClipboardHashStore = MemoryClipboardHashStore(),
                category: Category = .product) {
        self.clock = clock
        self.store = store
        key = category.rawValue
    }

    public func recentlyPrompted(_ hash: String) -> Bool {
        let now = clock()
        return stamps().contains { $0.hash == hash && ClipboardClassifier.withinWindow(now - $0.atMs) }
    }

    @discardableResult
    public func record(_ hash: String) -> Bool {
        let now = clock()
        let kept = stamps().filter { $0.hash != hash && ClipboardClassifier.withinWindow(now - $0.atMs) }
        let next = kept + [ClipboardPromptStamp(hash: hash, atMs: now)]
        return (try? store.write(key, next.map { "\($0.hash)@\($0.atMs)" }.joined(separator: ","))) != nil
    }

    public func stamps() -> [ClipboardPromptStamp] {
        (store.read(key) ?? "").split(separator: ",").compactMap { entry in
            let parts = entry.split(separator: "@", maxSplits: 1)
            guard parts.count == 2, !parts[0].isEmpty, let at = Int64(parts[1]) else { return nil }
            return ClipboardPromptStamp(hash: String(parts[0]), atMs: at)
        }
    }

    public func clear() throws {
        try store.write(key, nil)
    }
}

/// 系统剪贴板端口（App 给 UIPasteboard 实现；测试用假实现计数）。只暴露 changeCount、模式探测与写入：自动识别不读正文（brief §3 iOS），
/// 正文只经用户点击的系统粘贴控件交给 App（UIPasteControl）。
@MainActor
public protocol SystemClipboard: AnyObject {
    var changeCount: Int { get }
    /// detectPatterns（probableWebURL、links）：命中返回 true；不得调 detectValues 或读 `.string`。
    func detectLink(_ completion: @escaping @MainActor (Bool) -> Void)
    func write(_ text: String)
}

/// App 写剪贴板的唯一入口（桥 clipboard.write、复制口令 copy_tpwd、各原生复制按钮）：写入前先确认自写 hash 已落盘，失败不写并返回 false
/// （共性第 23、25 条）；写入后记下 changeCount 与本次开机标识（iOS 第一道：只作可以不探测的提示，D10-1753）。
@MainActor
public final class ClipboardWriter {
    /// 写入成功的旁路（不带内容）：只供 App 的 Debug 只读记录用（APP-12v `debug.me.log` 的 `copy`）；生产为 nil。
    public static var writeObserver: (() -> Void)?

    private let system: SystemClipboard
    private let ledger: ClipboardWriteLedger

    private let allowed: @MainActor () -> Bool

    public init(
        system: SystemClipboard,
        ledger: ClipboardWriteLedger,
        allowed: @escaping @MainActor () -> Bool = { true }
    ) {
        self.allowed = allowed
        self.system = system
        self.ledger = ledger
    }

    @discardableResult
    public func write(_ text: String) -> Bool {
        guard allowed(), ledger.record(text) else { return false }
        system.write(text)
        ledger.recordChangeCount(system.changeCount)
        Self.writeObserver?()
        return true
    }
}
