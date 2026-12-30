import CryptoKit
import Foundation
import HomeCore
import ImageIO
import Lottie

/// 对齐 BR-TEXT-26 和服务端 popup-asset.ts。校验不在主线程做，播放器只接收内存模型。
struct HomeAnimationFile: Sendable {
    let animation: LottieAnimation
    let images: [String: CGImage]

    @concurrent
    static func verified(_ data: Data, source: HomePopupAnimation) async -> HomeAnimationFile? {
        guard !Task.isCancelled, !data.isEmpty, data.count <= HomePopupAnimation.maxBytes,
              SHA256.hash(data: data).map({ String(format: "%02x", $0) }).joined() == source.digest,
              String(data: data, encoding: .utf8) != nil,
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              validHeader(json), validComposition(json),
              let images = embeddedImages(json), !Task.isCancelled,
              let animation = try? LottieAnimation.from(data: data, strategy: .legacyCodable),
              animation.duration.isFinite, animation.duration > 0, animation.duration <= 3,
              !Task.isCancelled else { return nil }
        return HomeAnimationFile(animation: animation, images: images)
    }

    private static func validHeader(_ json: [String: Any]) -> Bool {
        guard let version = json["v"] as? String, !version.isEmpty,
              json["layers"] is [[String: Any]], let width = number(json["w"]), let height = number(json["h"]),
              width > 0, height > 0, Int32(exactly: width) != nil, Int32(exactly: height) != nil,
              let rate = number(json["fr"]), rate > 0, let first = number(json["ip"]),
              let last = number(json["op"]), last > first else { return false }
        let seconds = (last - first) / rate
        return seconds.isFinite && seconds <= 3 && (seconds * 1000).rounded() > 0
    }

    /// 只接受可在端内展开的非空图层。预合成引用缺失、循环、过深或包含音轨都直接使用静态图。
    private static func validComposition(_ json: [String: Any]) -> Bool {
        typealias Layer = [String: Any]
        guard let layers = json["layers"] as? [Layer], !layers.isEmpty,
              let assets = (json["assets"] ?? []) as? [Layer] else { return false }
        var byID: [String: Layer] = [:]
        for asset in assets {
            guard let id = asset["id"] as? String, byID[id] == nil else { return false }
            byID[id] = asset
        }
        var budget = 2048
        func canDraw(_ group: [Layer], ancestors: Set<String>) -> Bool {
            guard ancestors.count <= 32, !group.isEmpty else { return false }
            for layer in group {
                budget -= 1
                guard budget >= 0, !Task.isCancelled, let kind = number(layer["ty"]), kind != 6 else { return false }
                if kind == 0 || kind == 2 {
                    guard let id = layer["refId"] as? String, let asset = byID[id] else { return false }
                    if kind == 2 {
                        guard asset["p"] is String else { return false }
                    } else {
                        guard let nested = asset["layers"] as? [Layer], !ancestors.contains(id),
                              canDraw(nested, ancestors: ancestors.union([id])) else { return false }
                    }
                }
            }
            return true
        }
        return canDraw(layers, ancestors: [])
    }

    private static func number(_ value: Any?) -> Double? {
        guard let number = value as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID(),
              number.doubleValue.isFinite else { return nil }
        return number.doubleValue
    }

    /// 无 p 的预合成不需要资源。内嵌图片由此处一次性解码，绝不从素材给出的网址、磁盘路径或 Bundle 读取。
    private static func embeddedImages(_ json: [String: Any]) -> [String: CGImage]? {
        guard let assets = (json["assets"] ?? []) as? [[String: Any]] else { return nil }
        var result: [String: CGImage] = [:]
        var remaining = 8 * 1024 * 1024
        for asset in assets where asset["p"] != nil {
            guard let name = asset["p"] as? String, let separator = name.firstIndex(of: ","),
                  name.prefix(upTo: separator).lowercased().hasPrefix("data:image/"),
                  name.prefix(upTo: separator).lowercased().hasSuffix(";base64"),
                  let data = Data(base64Encoded: String(name[name.index(after: separator)...])),
                  let image = embeddedImage(data) else { return nil }
            remaining -= image.height * image.bytesPerRow
            guard remaining >= 0 else { return nil }
            result[name] = image
        }
        return result
    }

    private static func embeddedImage(_ data: Data) -> CGImage? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              CGImageSourceGetStatus(source) == .statusComplete, CGImageSourceGetCount(source) == 1,
              let meta = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = meta[kCGImagePropertyPixelWidth] as? Int,
              let height = meta[kCGImagePropertyPixelHeight] as? Int,
              (1...8192).contains(width), (1...8192).contains(height) else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceThumbnailMaxPixelSize: min(max(width, height), 1280),
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
        ]
        return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
    }
}

struct HomeInlineImageProvider: AnimationImageProvider {
    let images: [String: CGImage]
    var cacheEligible: Bool {
        false
    }

    func imageForAsset(asset: ImageAsset) -> CGImage? {
        images[asset.name]
    }
}
