import CryptoKit
import Foundation

/// K08。盐只进安全存储。普通记录只保存盐标识、内容指纹和时间，不用原文作键。
public protocol ClipboardSaltStore: Sendable {
    func loadSalt() throws -> Data?
    func saveSalt(_ data: Data) throws
    func eraseSalt() throws
}

public final class MemoryClipboardSaltStore: ClipboardSaltStore, @unchecked Sendable {
    private let lock = NSLock()
    private var value: Data?

    public init() {}

    public func loadSalt() throws -> Data? {
        lock.withLock { value }
    }

    public func saveSalt(_ data: Data) throws {
        lock.withLock { value = data }
    }

    public func eraseSalt() throws {
        lock.withLock { value = nil }
    }
}

public struct ClipboardFingerprint {
    let saltID: String
    private let key: SymmetricKey

    init?(_ salt: Data) {
        guard salt.count == 32 else { return nil }
        key = SymmetricKey(data: salt)
        saltID = Self.hex(SHA256.hash(data: salt).prefix(8))
    }

    func hash(_ text: String) -> String {
        Self.hex(HMAC<SHA256>.authenticationCode(for: Data(text.utf8), using: key))
    }

    private static func hex(_ bytes: some Sequence<UInt8>) -> String {
        bytes.map { String(format: "%02x", $0) }.joined()
    }
}

/// 读取不新建盐。首次记录或轮换时必须先清掉旧记录，安全存储不可用时不回退到普通摘要。
public final class ClipboardFingerprints {
    static let marker = "clipboard_salt_id"
    private let store: ClipboardHashStore
    private let salt: any ClipboardSaltStore
    private let random: () -> Data
    private var needsReset = false

    public convenience init(store: ClipboardHashStore) {
        self.init(store: store, salt: store.clipboardSalt, random: {
            SymmetricKey(size: .bits256).withUnsafeBytes { Data($0) }
        })
    }

    init(store: ClipboardHashStore, salt: any ClipboardSaltStore, random: @escaping () -> Data) {
        self.store = store
        self.salt = salt
        self.random = random
    }

    public func digest(_ text: String, create: Bool) -> String? {
        guard let fingerprint = try? current(create: create) else { return nil }
        return fingerprint.hash(text)
    }

    /// 无记录（包括已换盐）是 false，安全存储无法读取则无法判断。后者不能当作新内容处理。
    public func wasPrompted(_ text: String, history: PromptHistory) -> Bool? {
        do {
            guard let fingerprint = try current(create: false) else { return false }
            return history.recentlyPrompted(fingerprint.hash(text))
        } catch {
            return nil
        }
    }

    /// 首次升级即可抹除旧版本未加盐的内容记录，不触碰安全存储、不新建盐。
    public func removeLegacyRecords() throws {
        guard store.read(Self.marker) == nil else { return }
        try discardEntries()
    }

    public func withdraw() throws {
        needsReset = true
        var failure: Error?
        do { try salt.eraseSalt() } catch { failure = error }
        do { try discardEntries() } catch { failure = error }
        if let failure {
            throw failure
        }
    }

    private func current(create: Bool) throws -> ClipboardFingerprint? {
        let data: Data
        if let stored = try salt.loadSalt() {
            data = stored
        } else {
            guard create else { return nil }
            data = random()
            guard data.count == 32 else { return nil }
            try salt.saveSalt(data)
            guard try salt.loadSalt() == data else { return nil }
        }
        guard let current = ClipboardFingerprint(data) else { throw ClipboardStoreError.writeFailed }
        if needsReset || store.read(Self.marker) != current.saltID {
            guard create else { return nil }
            needsReset = true
            try discardEntries()
            try store.write(Self.marker, current.saltID)
            guard store.read(Self.marker) == current.saltID else { throw ClipboardStoreError.writeFailed }
            needsReset = false
        }
        return current
    }

    private func discardEntries() throws {
        let keys = [Self.marker, ClipboardWriteLedger.hashKey, PromptHistory.Category.product.rawValue,
                    PromptHistory.Category.invite.rawValue]
        var failed = false
        for key in keys where store.read(key) != nil {
            do { try store.write(key, nil) } catch { failed = true }
        }
        if failed {
            throw ClipboardStoreError.writeFailed
        }
    }
}

/// BR-INV-04。完成触发条件与账号资格判断后才调用。只有真正出条时才写入记录。
public struct InviteDedupDecision: Equatable, Sendable {
    public let show: Bool
    public let record: Bool
    public let reasonRaw: String?

    public static func decide(
        manual: Bool, entry: String?, fingerprint: String?,
        selfWritten: (String) -> Bool, recentlyPrompted: (String) -> Bool
    ) -> Self {
        if manual, entry == ManualPasteAction.entryLoginInvite {
            return Self(show: false, record: false, reasonRaw: "not_prompt_purpose")
        }
        guard let fingerprint else {
            return Self(show: manual, record: false, reasonRaw: "salt_unavailable")
        }
        if !manual, selfWritten(fingerprint) {
            return Self(show: false, record: false, reasonRaw: "self_written")
        }
        if recentlyPrompted(fingerprint) {
            return Self(show: false, record: false, reasonRaw: "prompted_recently")
        }
        return Self(show: true, record: true, reasonRaw: nil)
    }
}
