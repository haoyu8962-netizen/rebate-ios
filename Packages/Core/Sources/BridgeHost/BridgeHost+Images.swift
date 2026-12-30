import Foundation

/// 仅受信容器的原生图片出口。预览不申请相册权限，保存需逐张复核调用归属。
@MainActor
public protocol BridgeImages: AnyObject {
    func previewImages(_ urls: [String], at index: Int) -> BridgeOutcome
    func closeImagePreview()
    func saveImages(_ urls: [String], isCurrent: @escaping @MainActor () -> Bool) async -> BridgeOutcome
}

extension BridgeHost {
    func dispatchImages(_ method: String, _ params: [String: Any], owner: BridgeCallOwner) async -> BridgeOutcome {
        guard let images = services as? BridgeImages else { return .fail(BridgeCode.notSupported) }
        let urls = JSONKind.strings(params, "urls")
        if method == "media.previewImage" {
            guard let index = (params["index"] ?? 0) as? Int, urls.indices.contains(index) else {
                return .fail(BridgeCode.invalidParams)
            }
            return images.previewImages(urls, at: index)
        }
        return await images.saveImages(urls, isCurrent: actionValidity(method, owner))
    }
}
