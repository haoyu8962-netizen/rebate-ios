import UIKit
import UniformTypeIdentifiers

/// 扩展与主应用都从同一份内置清单核对数据。不生成或接收任意外部分享。
struct ShareFixture {
    static let marker = "com.couli.localchecks.fixture"
    static let sources = ["taobao", "jd", "pdd", "douyin"]
    static let kinds = ["text", "url", "image", "mixed"]
    static let ids = sources.flatMap { source in kinds.map { "share." + source + "." + $0 } }

    let source: String
    let kind: String
    var id: String {
        "share." + source + "." + kind
    }

    init?(_ id: String) {
        guard Self.ids.contains(id) else { return nil }
        let parts = id.components(separatedBy: ".")
        source = parts[1]
        kind = parts[2]
    }

    struct Part: Sendable {
        let type: String
        let bytes: Data

        /// 系统分享面板跨进程交给扩展的 public.url 可能是二进制属性列表。
        /// 仅从本地样例构造允许的完整表示并逐字节比对，不解析提供方传来的属性列表。
        func accepts(_ payload: Data) -> Bool {
            if payload == bytes {
                return true
            }
            guard type == UTType.url.identifier, let url = String(data: bytes, encoding: .utf8) else { return false }
            let known: [Any] = [url, "", [String: String]()]
            guard let encoded = try? PropertyListSerialization.data(
                fromPropertyList: known, format: .binary, options: 0
            ) else { return false }
            return payload == encoded
        }
    }

    private var sampleText: String {
        LabText.format("share.example", LabText.string("platform." + source))
    }

    // 保留 URL 类型供面板核对，不把真实站点或可交易链接交给系统。
    private var sampleURL: String {
        "https://\(source).example.invalid/cup"
    }

    var types: [String] {
        switch kind {
        case "text": [UTType.utf8PlainText.identifier]
        case "url": [UTType.url.identifier]
        case "image": [UTType.png.identifier]
        default: [UTType.utf8PlainText.identifier, UTType.url.identifier, UTType.png.identifier]
        }
    }

    func mark(_ index: Int) -> Data {
        Data("\(id)|\(index)".utf8)
    }

    @MainActor
    func parts() -> [Part] {
        types.compactMap { type in
            if type == UTType.png.identifier {
                guard let data = poster?.pngData() else { return nil }
                return Part(type: type, bytes: data)
            }
            return Part(type: type, bytes: Data((type == UTType.url.identifier ? sampleURL : sampleText).utf8))
        }
    }

    @MainActor
    var poster: UIImage? {
        guard let index = Self.sources.firstIndex(of: source) else { return nil }
        let size = CGSize(width: 240 + 8 * index, height: 160)
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        format.preferredRange = .standard
        return UIGraphicsImageRenderer(size: size, format: format).image { context in
            let canvas = context.cgContext
            UIColor(hue: CGFloat(index) / 4 + 0.04, saturation: 0.76, brightness: 0.79, alpha: 1).setFill()
            canvas.fill(CGRect(origin: .zero, size: size))
            UIColor.white.setFill()
            for dot in 0...index {
                let left = (size.width - 32 * CGFloat(index)) / 2 - 11 + CGFloat(32 * dot)
                canvas.fillEllipse(in: CGRect(x: left, y: 69, width: 22, height: 22))
            }
        }
    }

    var failed: LabRecord {
        LabRecord(id: id, page: .share, group: source, passed: false, details: ["kind": kind])
    }

    @MainActor
    func record() -> LabRecord {
        var info = ["kind": kind, "uti": types.joined(separator: ",")]
        if types.contains(UTType.utf8PlainText.identifier) {
            info["text"] = sampleText
        }
        if types.contains(UTType.url.identifier) {
            info["url"] = sampleURL
        }
        if types.contains(UTType.png.identifier), let image = poster?.cgImage {
            info["width"] = String(image.width)
            info["height"] = String(image.height)
        }
        return LabRecord(id: id, page: .share, group: source, passed: true, details: info)
    }
}
