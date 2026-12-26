#if DEBUG
import Foundation
import MeCore

/// 仅本机模拟器的合成示例。不读真实副本、账号或任何验证码。
enum DebugCopyFile {
    static let link = "https://copy.example.invalid/fixture.zip?test=preview"
    static func answer(method: String, path: String, mode: String?) -> (code: Int, data: String)? {
        guard method == "GET", let mode, DebugRouteAvailability.requested().contains("DataCopy") else { return nil }
        let now = Date()
        let formatter = ISO8601DateFormatter()
        let row: [String: Any] = [
            "copy_id": "demo", "status": "ready",
            "generated_at": formatter.string(from: now.addingTimeInterval(-300)),
            "expires_at": formatter.string(from: now.addingTimeInterval(86_100)),
        ]
        switch path {
        case "/v1/me/data-copies":
            return (0, DebugFakeMe.json(["items": mode == "empty" ? [] : [row]]))
        case "/v1/me/data-copies/demo/download":
            if mode == "expired" {
                return (30701, "{}")
            }
            let value = mode == "malformed" ? "http://copy.example.invalid/plain" : link
            return (
                0,
                DebugFakeMe.json(["url": value, "url_expires_at": formatter.string(from: now.addingTimeInterval(120))])
            )
        default: return nil
        }
    }

    // 用平台 data-copy-file.ts 生成的两个加密模拟文档。仅含合成文本，未保留提取码。
    static let zip = "UEsDBDMAAQhjAAAAIQAAAAAAOgAAAB4AAAAKAAsAc2FtcGxlLnR4dAGZBwACAEFFAwAAoVykHUh12tIoo7XNM"
        + "GqIrksYLVMcX400lRVEiBXw0anDUWMh9z5hXCMhw27B5WEfsFHm1Ul9iv+9LVBLAwQzAAEIYwAAACEAAAAAAD"
        + "oAAAAeAAAACAALAGluZm8udHh0AZkHAAIAQUUDAAAdh9hqcm/Xc/RrTsmwL1HJgJ4H4omhNUVLVgLWVaxmRFF"
        + "HoXK086f4wASTCqepGQ7lEBFqeGgrRLTFUEsBAjMAMwABCGMAAAAhAAAAAAA6AAAAHgAAAAoACwAAAAAAAAAA"
        + "AAAAAAAAAHNhbXBsZS50eHQBmQcAAgBBRQMAAFBLAQIzADMAAQhjAAAAIQAAAAAAOgAAAB4AAAAIAAsAAAAAA"
        + "AAAAAAAAG0AAABpbmZvLnR4dAGZBwACAEFFAwAAUEsFBgAAAAACAAIAhAAAANgAAAAAAA=="

    static func sample(_ url: URL) throws -> CopyExportFile? {
        guard url.absoluteString == link,
              ProcessInfo.processInfo.arguments.contains(DebugFakeLoginServer.launchArgument),
              DebugFakeMe.shared.options["copies"] == "ready" else { return nil }
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: file) }
        guard let bytes = Data(base64Encoded: zip) else { throw CopyFileTransfer.Failure.invalidArchive }
        try bytes.write(to: file, options: [.completeFileProtection, .withoutOverwriting])
        return try CopyFileTransfer.prepare(file)
    }
}
#endif
