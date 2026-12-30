import Foundation

/// 详情图的顺序由联盟决定。保留主图和每个地址第一次出现的位置，不重组含签名的路径和查询串。
public enum ProductPhotos {
    public static func sources(_ product: [String: Any]) -> [URL] {
        var result: [URL] = []
        var seen: Set<String> = []
        func append(_ raw: Any?) {
            guard let raw = raw as? String, !raw.isEmpty, raw.utf8.count <= 2048,
                  let url = URL(string: raw), url.scheme?.lowercased() == "https",
                  url.user == nil, url.password == nil, url.host?.isEmpty == false,
                  url.port == nil || url.port == 443,
                  seen.insert(url.absoluteString).inserted else { return }
            result.append(url)
        }
        append(product["image"])
        if let images = product["images"] as? [Any] {
            for value in images {
                if result.count == 9 {
                    break
                }
                append((value as? [String: Any])?["url"])
            }
        }
        return result
    }
}
