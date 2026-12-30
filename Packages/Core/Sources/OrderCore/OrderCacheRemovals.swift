import CryptoKit
import Foundation

/// 详情的 30701 只影响同一份缓存、同一固定身份及相同订单号。
struct OrderUnavailable: Sendable {
    let owner: OrderOwner
    let orderId: String
    let error: OrderErrorView
}

/// 首次核对待定。只暂存原分区和本次新建的重启保护，不改任何可读缓存。
@MainActor
final class OrderUnconfirmedRemoval {
    var notice: OrderUnavailable?
    var exited = false
    var stagedDirectory: URL?

    init(_ notice: OrderUnavailable) {
        self.notice = notice
    }
}

public extension OrderCacheStore {
    /// 同一进程等身份恢复后再补取。进程被关闭则没有机会补取，下次读到该分区时先清理失效单。
    internal func holdUnavailable(_ removed: OrderUnavailable) -> OrderUnconfirmedRemoval {
        let held = removals.hold(removed)
        guard held.stagedDirectory == nil, removed.owner.identityKnown, !removed.orderId.isEmpty,
              !isPendingClear,
              let key = partitionKey(account: removed.owner.account, loginEpoch: removed.owner.loginEpoch)
        else { return held }
        let directory = root.appendingPathComponent(key, isDirectory: true)
        if removals.stage(removed.orderId, in: directory) {
            held.stagedDirectory = directory
        }
        return held
    }

    /// 第一次已确认，发布前身份暂不可读。只给固定分区留下独立摘要，原进程仍等同一身份恢复。
    internal func deferUnavailable(_ removed: OrderUnavailable) {
        guard removed.owner.identityKnown, !removed.orderId.isEmpty else { return }
        removals.deferred.removeAll { $0.owner == removed.owner && $0.orderId == removed.orderId }
        removals.deferred.append(removed)
        guard !isPendingClear,
              let key = partitionKey(account: removed.owner.account, loginEpoch: removed.owner.loginEpoch)
        else { return }
        removals.stage(removed.orderId, in: root.appendingPathComponent(key, isDirectory: true))
    }

    /// 此入口只在同一次会话核对已确认后调用。仍在栈内的首次未知详情自行补取，不抢在新结果前删除。
    func resumeUnavailable(for owner: OrderOwner) {
        guard owner.identityKnown else { return }
        let pending = removals.deferred + removals.unconfirmed.compactMap { $0.exited ? $0.notice : nil }
        removals.deferred.removeAll()
        removals.unconfirmed.removeAll { held in
            guard held.exited || held.notice?.owner != owner else { return false }
            held.notice = nil
            return true
        }
        for removed in pending where removed.owner == owner {
            removeUnavailable(removed)
        }
    }

    func discardDeferredRemovals() {
        removals.discardDeferred()
    }
}

/// 详情和两个 scope 分别原子写。分区只读时将待移除记录放到缓存根目录之外，重启仍拒绝展示失效订单。
@MainActor
final class OrderCacheRemovals {
    typealias Read = @MainActor (URL) -> [String: Any]?
    typealias Write = @MainActor (URL, [String: Any]) -> Bool

    struct Pending {
        var ids: Set<String>
        var digests: Set<String>

        func contains(_ id: String) -> Bool {
            ids.contains(id) || (!digests.isEmpty && digests.contains(Self.digest(id)))
        }

        static func digest(_ id: String) -> String {
            SHA256.hash(data: Data(id.utf8)).map { String(format: "%02x", $0) }.joined()
        }
    }

    var deferred: [OrderUnavailable] = []
    var unconfirmed: [OrderUnconfirmedRemoval] = []

    /// 仅由在途请求保留。较晚收到的失效通知必须挡住此前发出的响应，
    /// 即使另一详情已补取成功、待确认队列已清空，也不能再写回旧订单。
    final class DetailRead {
        let owner: OrderOwner
        let orderId: String
        var invalidated = false

        init(owner: OrderOwner, orderId: String) {
            self.owner = owner
            self.orderId = orderId
        }
    }

    private let reads = NSHashTable<DetailRead>.weakObjects()

    func beginRead(owner: OrderOwner, orderId: String) -> DetailRead {
        let read = DetailRead(owner: owner, orderId: orderId)
        reads.add(read)
        return read
    }

    func hold(_ notice: OrderUnavailable) -> OrderUnconfirmedRemoval {
        for read in reads.allObjects where read.owner == notice.owner && read.orderId == notice.orderId {
            read.invalidated = true
        }
        if let held = unconfirmed.first(where: {
            $0.notice?.owner == notice.owner && $0.notice?.orderId == notice.orderId
        }) {
            return held
        }
        let held = OrderUnconfirmedRemoval(notice)
        unconfirmed.append(held)
        return held
    }

    /// 只能抵消还未通过首次核对的结果。已经确认的队列和跨重启保护不受影响。
    func supersede(owner: OrderOwner, orderId: String, confirmedVisible: Bool = false) {
        unconfirmed.removeAll { held in
            guard held.notice?.owner == owner, held.notice?.orderId == orderId else { return false }
            // 仅更晚发出的有效详情能撤销本次标记。早先写盘失败或已确认的保护不能被它删除。
            if confirmedVisible, let dir = held.stagedDirectory,
               !deferred.contains(where: { $0.owner == owner && $0.orderId == orderId }) {
                let digest = Pending.digest(orderId)
                if staged[dir]?.contains(digest) == true, erase(backupDirectory(dir).appendingPathComponent(digest)) {
                    staged[dir]?.remove(digest)
                }
            }
            held.notice = nil
            return true
        }
    }

    func discardDeferred() {
        deferred.removeAll()
        unconfirmed.forEach { $0.notice = nil }
        unconfirmed.removeAll()
    }

    private var unfinished: [URL: Set<String>] = [:]
    /// 仅原进程暂缓消费自己新建的备用标记。重启后内存为空，同分区首次读缓存即执行原有清理。
    private var staged: [URL: Set<String>] = [:]

    /// 仅在全部缓存已清理后调用。独立标记删不掉时，保留原有的全量待清理保护。
    func reset(beside root: URL) -> Bool {
        discardDeferred()
        unfinished.removeAll()
        staged.removeAll()
        return erase(sibling(of: root))
    }

    private func sibling(of root: URL) -> URL {
        root.deletingLastPathComponent().appendingPathComponent(
            root.lastPathComponent + ".unavailable",
            isDirectory: true
        )
    }

    private func backupDirectory(_ dir: URL) -> URL {
        sibling(of: dir.deletingLastPathComponent()).appendingPathComponent(dir.lastPathComponent, isDirectory: true)
    }

    @discardableResult
    func stage(_ id: String, in dir: URL) -> Bool {
        guard !missing(dir) else { return false }
        let backup = backupDirectory(dir)
        let digest = Pending.digest(id)
        // 已有标记可能对应更早的写盘故障，不能延后它的清理。
        guard missing(backup.appendingPathComponent(digest)), protect([id], in: backup) else { return false }
        staged[dir, default: []].insert(digest)
        return true
    }

    /// 兼容旧版分区内记录。独立目录按分区、订单号摘要各存一个标记，不在文件名或文件内容写账号和订单号。
    func reconcile(adding id: String?, detail: URL, lists: [URL], read: Read, write: Write) -> Pending? {
        let dir = detail.deletingLastPathComponent()
        guard !missing(dir) else { return Pending(ids: [], digests: []) }
        let local = dir.appendingPathComponent("removing.json")
        let backup = backupDirectory(dir)
        if let id {
            staged[dir]?.remove(Pending.digest(id))
        }
        guard var pending = load(local: local, backup: backup) else { return nil }
        let held = staged[dir] ?? []
        pending.digests.subtract(held)
        pending.ids.formUnion(unfinished[dir] ?? [])
        if let id {
            pending.ids.insert(id)
        }
        guard !pending.ids.isEmpty || !pending.digests.isEmpty else { return pending }
        if id != nil || unfinished[dir] != nil {
            let saved = write(local, ["ids": Array(pending.ids)]) || protect(pending.ids, in: backup)
            unfinished[dir] = saved ? nil : pending.ids
        }
        var finished = removeEntries(pending, from: detail, list: false, read: read, write: write)
        for file in lists where !removeEntries(pending, from: file, list: true, read: read, write: write) {
            finished = false
        }
        if finished, erase(local), cleanBackup(backup, holding: held) {
            unfinished[dir] = nil
            return Pending(ids: [], digests: [])
        }
        return pending
    }

    /// 一笔恢复时不能顺带删掉同分区另一笔仍未发布的跨重启标记。
    private func cleanBackup(_ backup: URL, holding held: Set<String>) -> Bool {
        guard !held.isEmpty else { return erase(backup) }
        if missing(backup) {
            return true
        }
        guard let filenames = try? FileManager.default.contentsOfDirectory(atPath: backup.path) else { return false }
        return filenames.allSatisfy { held.contains($0) || erase(backup.appendingPathComponent($0)) }
    }

    private func load(local: URL, backup: URL) -> Pending? {
        var pending = Pending(ids: [], digests: [])
        do {
            if !missing(local) {
                let data = try Data(contentsOf: local)
                let object = try JSONSerialization.jsonObject(with: data) as? [String: Any]
                guard let ids = object?["ids"] as? [String] else { return nil }
                pending.ids = Set(ids)
            }
            if !missing(backup) {
                pending.digests = Set(try FileManager.default.contentsOfDirectory(atPath: backup.path))
            }
            return pending
        } catch {
            // 保护记录不可读时不按空集合处理，也不让通用缓存读取路径删除它。
            return nil
        }
    }

    private func protect(_ ids: Set<String>, in backup: URL) -> Bool {
        do {
            try FileManager.default.createDirectory(at: backup, withIntermediateDirectories: true)
            var root = backup.deletingLastPathComponent()
            var values = URLResourceValues()
            values.isExcludedFromBackup = true
            try? root.setResourceValues(values)
            for id in ids {
                let file = backup.appendingPathComponent(Pending.digest(id))
                if missing(file) {
                    try Data("1".utf8).write(
                        to: file,
                        options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication]
                    )
                }
            }
            return true
        } catch {
            // 两个位置都故障时进程内继续过滤；下次读写再尝试持久化。
            OrderLog.warn("orders: unavailable marker not persisted")
            return false
        }
    }

    private func missing(_ file: URL) -> Bool {
        do {
            // 只确认文件是否存在，无需读取文件属性。不可访问或无法判断时不能当作已清除。
            _ = try file.checkResourceIsReachable()
            return false
        } catch {
            let failure = error as NSError
            return failure.domain == NSCocoaErrorDomain &&
                (failure.code == CocoaError.Code.fileNoSuchFile.rawValue ||
                    failure.code == CocoaError.Code.fileReadNoSuchFile.rawValue)
        }
    }

    private func erase(_ file: URL) -> Bool {
        if !missing(file) {
            try? FileManager.default.removeItem(at: file)
        }
        return missing(file)
    }

    private func removeEntries(_ ids: Pending, from file: URL, list: Bool, read: Read, write: Write) -> Bool {
        guard var envelope = read(file) else { return missing(file) }
        let field = list ? "items" : "entries"
        guard var container = list ? envelope["data"] as? [String: Any] : envelope,
              let entries = container[field] as? [[String: Any]] else { return false }
        let kept = entries.filter { row in
            guard let id = row["order_id"] as? String else { return true }
            return !ids.contains(id)
        }
        guard kept.count != entries.count else { return true }
        if list {
            container[field] = kept
            envelope["data"] = container
        } else {
            envelope[field] = kept
        }
        return write(file, envelope)
    }
}
