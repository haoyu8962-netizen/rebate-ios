import Foundation

/// media.saveImage 只带顺序和结果，图片地址、内容、相册标识都不离开这次操作。
public enum ShareImageIssue: String, Error, Sendable {
    case permissionDenied = "permission_denied"
    case tooLarge = "too_large"
    case unsupportedType = "unsupported_type"
    case decodeFailed = "decode_failed"
    case downloadFailed = "download_failed"
    case timeout
}

public enum ShareImageResult: Equatable, Sendable {
    case saved
    /// 相册写入错误在契约中没有单独的原因，不把它错报成下载失败。
    case failed(ShareImageIssue?)
    case cancelled
}

public struct ShareImageReport: Equatable, Sendable {
    public let items: [ShareImageResult]
    public init(_ items: [ShareImageResult]) {
        self.items = items
    }

    public var total: Int {
        items.count
    }

    public var succeeded: Int {
        items.count(where: { $0 == .saved })
    }

    public var cancelled: Int {
        items.count(where: { $0 == .cancelled })
    }

    public var failed: Int {
        total - succeeded - cancelled
    }

    /// BR-TEXT-14 表 C。即使系统调用本身正常返回，也要核对实际张数。
    public var messageKey: String? {
        guard total > 0, cancelled == 0 else { return nil }
        if succeeded == 0 {
            return "share.save_images.failed"
        }
        return succeeded == total ? "share.saved" : "share.save_images.partial"
    }

    public var replacements: [String: String] {
        ["n": String(succeeded), "succeeded": String(succeeded), "total": String(total)]
    }

    public var bridgeData: [String: Any] {
        let entries = items.enumerated().map { index, item -> [String: Any] in
            var entry: [String: Any] = ["index": index]
            switch item {
            case .saved:
                entry["status"] = "saved"
            case .cancelled:
                entry["status"] = "cancelled"
            case let .failed(reason):
                entry["status"] = "failed"
                entry["reason"] = reason?.rawValue
            }
            return entry
        }
        return ["total": total, "succeeded": succeeded, "failed": failed, "cancelled": cancelled, "items": entries]
    }
}

/// 一次进页共享的相册操作。网格与大图按显示过的同一份图片去重，失败项仍可重试。
@MainActor
public final class ShareAlbum: ObservableObject {
    public typealias Current = @MainActor () -> Bool
    public typealias Save = @MainActor ([Data], @escaping Current) async -> ShareImageReport

    @Published public private(set) var saving = false
    public var save: Save?
    public var onReport: @MainActor (ShareImageReport) -> Void = { _ in }

    private var saved: Set<Data> = []
    private var task: Task<Void, Never>?
    private var left = false

    public init() {}

    public func start(
        _ images: [Data], single: Bool, isCurrent: @escaping Current,
        notify: @escaping @MainActor (String, [String: String]) -> Void
    ) {
        guard !left, !saving, !images.isEmpty, let save, isCurrent() else { return }
        var seen = saved
        let pending = images.filter { seen.insert($0).inserted }
        guard !pending.isEmpty else {
            notify(single ? "share.save_images.dedup_one" : "share.save_images.dedup_all", [:])
            return
        }
        saving = true
        task = Task { @MainActor [weak self] in
            let valid: Current = { [weak self] in self?.left == false && !Task.isCancelled && isCurrent() }
            defer {
                self?.saving = false
                self?.task = nil
            }
            guard valid() else { return }
            let report = await save(pending, valid)
            guard valid(), let self else { return }
            guard report.total == pending.count else {
                notify("share.save_images.failed", [:])
                return
            }
            for (data, item) in zip(pending, report.items) where item == .saved {
                saved.insert(data)
            }
            onReport(report)
            if let key = report.messageKey {
                notify(key, report.replacements)
            }
        }
    }

    func leave() {
        left = true
        task?.cancel()
        task = nil
        saving = false
        saved.removeAll()
    }
}
