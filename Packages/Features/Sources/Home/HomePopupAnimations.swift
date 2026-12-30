import DesignSystem
import Foundation
import HomeCore

/// 只保留最近一次解析完成的动效。网络请求由宿主执行，校验过的文件与普通图片共用受限的磁盘预算。
@MainActor
public final class HomePopupAnimations {
    public static let shared = HomePopupAnimations(cache: ProductImageLoader.shared.responseCache)
    public typealias Fetch = @Sendable (URL) async -> CachedURLResponse?
    private let cache: URLCache
    private struct Ready {
        let digest: String
        let file: HomeAnimationFile
        let reusable: Bool
    }

    private var current: Ready?
    private var pending: Pending?
    private struct Pending {
        let id: UUID
        let digest: String
        let work: Task<Void, Never>
    }

    init(cache: URLCache) {
        self.cache = cache
    }

    func ready(for source: HomePopupAnimation) -> HomeAnimationFile? {
        current?.digest == source.digest ? current?.file : nil
    }

    /// 禁止存储的响应只能交给一次展示，下一次预取不能复用。
    func take(for source: HomePopupAnimation) -> HomeAnimationFile? {
        guard let selected = ready(for: source) else { return nil }
        if current?.reusable == false {
            current = nil
        }
        return selected
    }

    @discardableResult
    public func prepare(_ source: HomePopupAnimation, fetch: @escaping Fetch) -> Task<Void, Never>? {
        if current?.reusable == false {
            current = nil
        }
        guard ready(for: source) == nil else { return nil }
        if let pending, pending.digest == source.digest {
            return pending.work
        }
        pending?.work.cancel()
        let id = UUID()
        let work = Task { [weak self, cache] in
            let result = await Self.read(source: source, cache: cache, fetch: fetch)
            guard let self, !Task.isCancelled, pending?.id == id else { return }
            pending = nil
            guard let (file, response) = result else { return }
            current = Ready(
                digest: source.digest,
                file: file,
                reusable: response == nil || response?.storagePolicy == .allowed
            )
            if let response, response.storagePolicy == .allowed {
                cache.storeCachedResponse(response, for: URLRequest(url: source.url))
            }
        }
        pending = Pending(id: id, digest: source.digest, work: work)
        return work
    }

    @concurrent
    private static func read(source: HomePopupAnimation, cache: URLCache,
                             fetch: Fetch) async -> (HomeAnimationFile, CachedURLResponse?)? {
        let request = URLRequest(url: source.url)
        if let cached = cache.cachedResponse(for: request) {
            if let file = await HomeAnimationFile.verified(cached.data, source: source) {
                return (file, nil)
            }
            guard !Task.isCancelled else { return nil }
            cache.removeCachedResponse(for: request)
        }
        guard !Task.isCancelled, let response = await fetch(source.url),
              let file = await HomeAnimationFile.verified(response.data, source: source) else { return nil }
        return (file, response)
    }

    public func clear() {
        pending?.work.cancel()
        pending = nil
        current = nil
    }
}
