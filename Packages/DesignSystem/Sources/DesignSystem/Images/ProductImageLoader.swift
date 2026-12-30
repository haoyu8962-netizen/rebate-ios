import Foundation
import UIKit

/// 显示层只持缩图。未压缩像素按实际行宽计费，磁盘由独立 URLCache 按服务器缓存策略管理。
@MainActor
public final class ProductImageLoader {
    public static let shared = ProductImageLoader()
    private let cache: URLCache
    private let memoryLimit: Int
    private var entries: [ProductImageRequest: Entry] = [:]
    private var recency: [ProductImageRequest] = []
    private(set) var memoryBytes = 0
    private var fetch: Fetch
    private var jobs: [ProductImageRequest: Job] = [:]
    private var pending: [ProductImageRequest] = []
    private var running = 0

    typealias Fetch = @Sendable (ProductImageRequest) async -> ProductImageResult?

    private struct Entry {
        let image: UIImage
        let expiry: ContinuousClock.Instant
        let cost: Int
    }

    private final class Job {
        let id = UUID()
        var task: Task<Void, Never>?
        var waiters: [UUID: CheckedContinuation<UIImage?, Never>] = [:]
    }

    private convenience init() {
        let cache = URLCache(
            memoryCapacity: 4 * 1024 * 1024,
            diskCapacity: 80 * 1024 * 1024,
            diskPath: "CouliProductImages"
        )
        let source = ImageSession(configuration: ProductImageRequest.configuration(cache: cache))
        self.init(cache: cache, memoryLimit: 32 * 1024 * 1024) { await source.load($0) }
    }

    /// 由宿主装配传输协议。换会话必须隔离旧请求、旧响应与缩图。
    public func configure(protocolClasses: [URLProtocol.Type]) {
        clear()
        let config = ProductImageRequest.configuration(cache: cache)
        config.protocolClasses = protocolClasses + (config.protocolClasses ?? [])
        let source = ImageSession(configuration: config)
        fetch = { await source.load($0) }
    }

    init(cache: URLCache, memoryLimit: Int, fetch: @escaping Fetch) {
        self.cache = cache
        self.memoryLimit = memoryLimit
        self.fetch = fetch
    }

    public var responseCache: URLCache {
        cache
    }

    /// 首页弹窗就绪检查与首屏预取共用请求，调用者取消后只移除自己的订阅。
    public func prepare(_ url: URL, pixels: Int) async -> Bool {
        await picture(url, pixels: pixels) != nil
    }

    /// 调用方在本次展示期间可持有图片。禁止缓存的响应仍不放入内存表或磁盘。
    public func picture(_ url: URL, pixels: Int) async -> UIImage? {
        guard let request = ProductImageRequest(url, pixels: pixels) else { return nil }
        return await image(for: request)
    }

    func cached(_ request: ProductImageRequest) -> UIImage? {
        guard let key = recency.last(where: { $0.url == request.url && $0.pixels >= request.pixels }),
              let entry = entries[key] else { return nil }
        guard entry.expiry > ContinuousClock.now else {
            evict(key)
            return nil
        }
        if key != recency.last {
            recency.removeAll { $0 == key }
            recency.append(key)
        }
        return entry.image
    }

    func image(for request: ProductImageRequest) async -> UIImage? {
        guard !Task.isCancelled else { return nil }
        if let existing = cached(request) {
            return existing
        }
        let key = jobs.keys.first { $0.url == request.url && $0.pixels >= request.pixels } ?? request
        let subscriber = UUID()
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                let job = jobs[key] ?? Job()
                job.waiters[subscriber] = continuation
                if jobs[key] == nil {
                    jobs[key] = job
                    pending.append(key)
                }
                startPending()
            }
        } onCancel: {
            Task { @MainActor [weak self] in self?.cancel(subscriber, key: key) }
        }
    }

    private func startPending() {
        while running < 4, !pending.isEmpty {
            let request = pending.removeFirst()
            guard let job = jobs[request], job.task == nil else { continue }
            running += 1
            job.task = Task { [weak self, fetch, id = job.id] in
                guard !Task.isCancelled else { return }
                let result = await fetch(request)
                self?.finish(request, id: id, result: result)
            }
        }
    }

    private func finish(_ request: ProductImageRequest, id: UUID, result: ProductImageResult?) {
        guard let job = jobs[request], job.id == id else { return }
        jobs.removeValue(forKey: request)
        running -= 1
        if let result {
            store(result, for: request)
        }
        for waiter in job.waiters.values {
            waiter.resume(returning: result?.image)
        }
        startPending()
    }

    private func cancel(_ subscriber: UUID, key: ProductImageRequest) {
        guard let job = jobs[key], let waiter = job.waiters.removeValue(forKey: subscriber) else { return }
        waiter.resume(returning: nil)
        if job.waiters.isEmpty {
            jobs.removeValue(forKey: key)
            pending.removeAll { $0 == key }
            if let task = job.task {
                task.cancel()
                running -= 1
            }
            startPending()
        }
    }

    private func store(_ result: ProductImageResult, for key: ProductImageRequest) {
        guard let source = result.image.cgImage, result.lifetime > 0 else { return }
        let cost = source.bytesPerRow * source.height
        guard cost > 0, cost <= memoryLimit else { return }
        evict(key)
        while memoryBytes + cost > memoryLimit || recency.count >= 128 {
            guard let leastRecent = recency.first else { break }
            evict(leastRecent)
        }
        entries[key] = Entry(
            image: result.image,
            expiry: .now.advanced(by: .seconds(result.lifetime)),
            cost: cost
        )
        recency.append(key)
        memoryBytes += cost
    }

    private func evict(_ key: ProductImageRequest) {
        guard let entry = entries.removeValue(forKey: key) else { return }
        memoryBytes -= entry.cost
        recency.removeAll { $0 == key }
    }

    public func clear() {
        let previous = jobs
        jobs.removeAll()
        running = 0
        pending.removeAll()
        for job in previous.values {
            job.task?.cancel()
            for waiter in job.waiters.values {
                waiter.resume(returning: nil)
            }
        }
        entries.removeAll()
        recency.removeAll()
        memoryBytes = 0
        cache.removeAllCachedResponses()
    }
}

/// 每个下载闭包持有自己的会话。替换传输配置时先取消订阅，最后一个旧调用退出后再销毁会话，
/// 避免正在跨执行器调度的 bytes(from:) 在已销毁的会话上建任务。
private final class ImageSession: Sendable {
    private let session: URLSession

    init(configuration: URLSessionConfiguration) {
        session = URLSession(configuration: configuration, delegate: ProductImageSessionPolicy(), delegateQueue: nil)
    }

    func load(_ request: ProductImageRequest) async -> ProductImageResult? {
        guard !Task.isCancelled else { return nil }
        defer { withExtendedLifetime(self) {} }
        return await request.load(session: session)
    }

    deinit {
        session.invalidateAndCancel()
    }
}
