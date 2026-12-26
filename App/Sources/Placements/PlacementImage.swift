import CryptoKit
import DesignSystem
import HomeCore
import ImageIO
import SwiftUI

struct PlacementIcon: View {
    let item: PlacementItem
    @State private var image: UIImage?

    var body: some View {
        Group {
            if let image {
                Image(uiImage: image).renderingMode(.original).resizable().scaledToFit()
            } else {
                CouliIconView(.help)
            }
        }
        .frame(width: CouliComponentMetric.iconDefault, height: CouliComponentMetric.iconDefault)
        .task(id: item.image) {
            image = nil
            guard let raw = item.image, let digest = item.digest,
                  let result = await PlacementImage.fetch(raw, digest: digest), !Task.isCancelled else { return }
            image = result
        }
    }
}

enum PlacementImage {
    static let iconLimit = 512 * 1024

    /// 单独的无 Cookie 会话，不接受跳转。图标同时核对内容摘要、编码类型与画布。
    @concurrent static func fetch(_ raw: String, digest: String? = nil) async -> UIImage? {
        guard let url = URL(string: raw), ShareImageDownload.acceptable(url), !Task.isCancelled else { return nil }
        let vector = digest != nil && url.pathExtension == "svg"
        let limit = digest == nil ? 4 * 1024 * 1024 : iconLimit
        let data: Data? = if vector {
            try? await vectorData(url)
        } else {
            try? await ShareImageDownload.fetch(url, timeout: 8, limit: limit)
        }
        guard let data, !Task.isCancelled else { return nil }
        return decode(data, digest: digest, vector: vector)
    }

    static func decode(_ data: Data, digest: String?, vector: Bool) -> UIImage? {
        if let digest {
            guard data.count <= iconLimit,
                  SHA256.hash(data: data).map({ String(format: "%02x", $0) }).joined() == digest else { return nil }
            if vector {
                return CouliVectorIcon.image(data)
            }
            guard let image = UIImage(data: data)?.cgImage, data.starts(with: [137, 80, 78, 71, 13, 10, 26, 10]),
                  image.width == 120, image.height == 120 else { return nil }
            return UIImage(cgImage: image, scale: 3, orientation: .up)
        }
        guard !vector, let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceThumbnailMaxPixelSize: 1440,
            kCGImageSourceCreateThumbnailWithTransform: true,
        ]
        guard let cg = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { return nil }
        return UIImage(cgImage: cg)
    }

    private static func vectorData(_ url: URL) async throws -> Data? {
        let session = URLSession(configuration: ShareImageDownload.sessionConfig(timeout: 8),
                                 delegate: ShareImageDownload(), delegateQueue: nil)
        defer { session.invalidateAndCancel() }
        let (bytes, response) = try await session.bytes(from: url)
        guard response.url == url, (response as? HTTPURLResponse)?.statusCode == 200,
              response.mimeType?.lowercased() == "image/svg+xml", response.expectedContentLength <= iconLimit
        else { return nil }
        var data = Data()
        for try await byte in bytes {
            guard data.count < iconLimit, !Task.isCancelled else { return nil }
            data.append(byte)
        }
        return data
    }
}

/// 运营位 id 只是当前列表的下标。相同位置换素材时，在新图可用之前不能展示上一条活动的图。
struct PlacementArtwork {
    private var images: [String: UIImage] = [:]

    subscript(source: String?) -> UIImage? {
        get { source.flatMap { images[$0] } }
        set {
            guard let source else { return }
            images[source] = newValue
        }
    }

    mutating func keep(_ sources: [String]) {
        let valid = Set(sources)
        images = images.filter { valid.contains($0.key) }
    }
}
