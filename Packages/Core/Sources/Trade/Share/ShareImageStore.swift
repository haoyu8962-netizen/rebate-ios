import Foundation

/// 分享页的素材图（APP-13s F3 / F4 / F6）：按格取一次图片字节并留在内存，网格、大图预览与系统分享都用这同一份字节
/// （交给系统的是本页显示的那份，不另取）。只接受 https 地址；取不到、不是图片按失败，可逐格重试。
@MainActor
public final class ShareImageStore: ObservableObject {
    public enum State: Equatable, Sendable {
        case loading
        case loaded
        case failed
    }

    public typealias Fetch = @Sendable (URL) async throws -> Data
    /// 把字节解成可显示的图片（App 给 UIImage(data:)）；解不出按失败。
    public typealias Decode = @MainActor (Data) -> AnyObject?

    @Published public private(set) var states: [Int: State] = [:]
    /// 某格加载成功（分享页据此给默认选中）。
    public var onLoaded: (@MainActor (Int) -> Void)?

    private var urls: [Int: URL] = [:]
    private var bytes: [Int: Data] = [:]
    private var decoded: [Int: AnyObject] = [:]
    private var tasks: [Int: Task<Void, Never>] = [:]
    private var generation = 0
    private let fetch: Fetch
    private let decode: Decode

    public init(fetch: @escaping Fetch, decode: @escaping Decode) {
        self.fetch = fetch
        self.decode = decode
    }

    /// 换一组素材（之前的全部作废）。
    public func load(_ materials: [ShareMaterial]) {
        cancel()
        for material in materials {
            urls[material.index] = Self.httpsURL(material.url)
            start(material.index)
        }
    }

    public func state(_ index: Int) -> State {
        states[index] ?? .loading
    }

    public func isLoaded(_ index: Int) -> Bool {
        state(index) == .loaded
    }

    /// 已取到的字节（系统分享写临时文件用）。
    public func data(_ index: Int) -> Data? {
        bytes[index]
    }

    /// 已解出的图片（网格、预览显示用）。
    public func image(_ index: Int) -> AnyObject? {
        decoded[index]
    }

    /// 失败的一格重新取（加载中、已加载的不动）。
    public func retry(_ index: Int) {
        guard state(index) == .failed else { return }
        start(index)
    }

    /// 网页预览只保留当前页和左右相邻的图片。超出范围的立即取消，回到该页时重新载入。
    public func preview(_ sources: [URL], at current: Int) {
        guard sources.indices.contains(current) else { return }
        let window = sources.indices.filter { abs($0 - current) <= 1 }
        for index in Array(urls.keys) where !window.contains(index) || urls[index] != sources[index] {
            tasks.removeValue(forKey: index)?.cancel()
            urls[index] = nil
            bytes[index] = nil
            decoded[index] = nil
            states[index] = nil
        }
        for index in window where states[index] == nil {
            urls[index] = Self.httpsURL(sources[index].absoluteString)
            start(index)
        }
    }

    /// 作废全部在途加载并清空本页素材（离开页面）。
    public func cancel() {
        for task in tasks.values {
            task.cancel()
        }
        tasks = [:]
        generation += 1
        urls = [:]
        bytes = [:]
        decoded = [:]
        states = [:]
    }

    private func start(_ index: Int) {
        states[index] = .loading
        guard let url = urls[index] else {
            states[index] = .failed
            return
        }
        let gen = generation
        let fetch = fetch
        tasks[index] = Task { @MainActor [weak self] in
            let data = try? await fetch(url)
            guard let self, !Task.isCancelled, gen == generation else { return }
            tasks[index] = nil
            guard let data, !data.isEmpty, let image = decode(data) else {
                states[index] = .failed
                return
            }
            bytes[index] = data
            decoded[index] = image
            states[index] = .loaded
            onLoaded?(index)
        }
    }

    /// 只接受绝对 https 地址（与商品图组件同口径）。
    static func httpsURL(_ text: String) -> URL? {
        guard !text.isEmpty, let url = URL(string: text), url.scheme?.lowercased() == "https",
              url.host?.isEmpty == false, url.user == nil, url.password == nil, url.port == nil || url.port == 443
        else { return nil }
        return url
    }
}
