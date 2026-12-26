import ClientCore
import Foundation
import Photos
import Trade

/// 只从用户点选的保存入口调用。每批申请一次仅添加权限，先后处理每张，不把整批图片缓存在内存中。
@MainActor
final class SharePhotoWriter {
    enum Input: Sendable {
        /// 商品页已经通过 ShareImageDownload 检查且正在展示的原图。
        case displayed(Data)
        case remote(URL)
    }

    typealias Ask = @MainActor (@escaping ShareAlbum.Current) async -> PermissionResult
    typealias Fetch = @MainActor (URL, TimeInterval) async throws -> Data
    typealias Write = @MainActor (Data) async -> ShareImageResult

    private let ask: Ask
    private let fetch: Fetch
    private let write: Write
    private let now: () -> ContinuousClock.Instant
    private var running = false

    convenience init(permissions: AppPermissions) {
        self.init(ask: { current in
            await permissions.request("photos", isValid: { MainActor.assumeIsolated { current() } })
        }, fetch: { url, seconds in
            try await ShareImageDownload.fetch(url, timeout: seconds)
        }, write: Self.add)
    }

    init(ask: @escaping Ask, fetch: @escaping Fetch, write: @escaping Write,
         now: @escaping () -> ContinuousClock.Instant = { .now }) {
        self.ask = ask
        self.fetch = fetch
        self.write = write
        self.now = now
    }

    func save(_ images: [Input], isCurrent: @escaping ShareAlbum.Current) async -> ShareImageReport {
        let cancelled = ShareImageReport(Array(repeating: .cancelled, count: images.count))
        guard !running, !images.isEmpty, !Task.isCancelled, isCurrent() else { return cancelled }
        running = true
        defer { running = false }
        let permission = await ask { !Task.isCancelled && isCurrent() }
        guard !Task.isCancelled, isCurrent(), permission.resultRaw != PermissionResultRaw.cancelled else {
            return cancelled
        }
        guard permission.granted else {
            return ShareImageReport(Array(repeating: .failed(.permissionDenied), count: images.count))
        }
        // 用户阅读和系统授权不计入下载截止时间。不抢在系统写入回调前宣告成功、失败或重试。
        let deadline = now() + .seconds(60)
        var results: [ShareImageResult] = []
        for input in images {
            guard !Task.isCancelled, isCurrent() else {
                results += Array(repeating: .cancelled, count: images.count - results.count)
                break
            }
            await results.append(saveOne(input, deadline: deadline, isCurrent: isCurrent))
        }
        return ShareImageReport(results)
    }

    private func saveOne(_ input: Input, deadline: ContinuousClock.Instant,
                         isCurrent: ShareAlbum.Current) async -> ShareImageResult {
        let start = now()
        let end = min(deadline, start + .seconds(15))
        guard start < end else { return .failed(.timeout) }
        let data: Data
        do {
            switch input {
            case let .displayed(bytes):
                data = bytes
            case let .remote(url):
                let budget = start.duration(to: end).components
                data = try await fetch(url, Double(budget.seconds) + Double(budget.attoseconds) / 1e18)
            }
        } catch {
            if Task.isCancelled || !isCurrent() || error is CancellationError {
                return .cancelled
            }
            return .failed(error as? ShareImageIssue ?? .downloadFailed)
        }
        guard !Task.isCancelled, isCurrent() else { return .cancelled }
        guard now() < end else { return .failed(.timeout) }
        guard !data.isEmpty else { return .failed(.decodeFailed) }
        guard data.count <= ShareImageDownload.byteLimit else { return .failed(.tooLarge) }
        return await write(data)
    }

    private static func add(_ data: Data) async -> ShareImageResult {
        guard !Task.isCancelled else { return .cancelled }
        guard PermissionSystem.photosStatus(PHPhotoLibrary.authorizationStatus(for: .addOnly))
            == PermissionStatusRaw.granted else { return .failed(.permissionDenied) }
        do {
            try await PHPhotoLibrary.shared().performChanges {
                PHAssetCreationRequest.forAsset().addResource(with: .photo, data: data, options: nil)
            }
            return .saved
        } catch {
            return .failed(nil)
        }
    }
}
