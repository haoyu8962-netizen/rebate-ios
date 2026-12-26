@testable import DesignSystem
import Foundation
import UIKit
import XCTest

@MainActor
final class ProductImageLoaderTests: XCTestCase {
    private let cache = URLCache(memoryCapacity: 0, diskCapacity: 0)

    private func request(_ name: String, pixels: Int = 300) throws -> ProductImageRequest {
        let url = URL(string: "https://images.example.test/\(name).png")
        return try XCTUnwrap(ProductImageRequest(url, pixels: pixels))
    }

    private func image(_ width: CGFloat = 16, _ height: CGFloat = 16) -> UIImage {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        return UIGraphicsImageRenderer(size: CGSize(width: width, height: height), format: format).image { context in
            UIColor.blue.setFill()
            context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        }
    }

    func testPublicRequestsOnlyCarryImagePreferences() throws {
        let config = ProductImageRequest.configuration(cache: cache)
        XCTAssertFalse(config.httpShouldSetCookies)
        XCTAssertNil(config.httpCookieStorage)
        XCTAssertNil(config.urlCredentialStorage)
        XCTAssertTrue(config.urlCache === cache)
        XCTAssertEqual(config.requestCachePolicy, .useProtocolCachePolicy)
        XCTAssertEqual(config.httpMaximumConnectionsPerHost, 4)
        XCTAssertEqual(config.httpAdditionalHeaders as? [String: String], ["Accept": "image/*"])
        for raw in ["file:///image", "http://img.test/path", "https://u@img.test/path", "  ", "/relative"] {
            XCTAssertNil(ProductImageSource.url(raw), raw)
            XCTAssertNil(ProductImageRequest(URL(string: raw), pixels: 1), raw)
        }
        XCTAssertNil(ProductImageRequest(nil, pixels: 400))
        XCTAssertNil(ProductImageRequest(try request("one").url, pixels: 0))
    }

    func testThumbnailDownsamplesAndRetainsOriginalAspectRatio() throws {
        let bytes = try XCTUnwrap(image(2400, 1200).pngData())
        let tile = try request("tile")
        let result = try XCTUnwrap(tile.decode(bytes)?.cgImage)
        XCTAssertEqual(result.width, 320)
        XCTAssertEqual(result.height, 160)
        XCTAssertEqual(try request("huge", pixels: 16_384).pixels, 2048)
        let small = try XCTUnwrap(image().pngData())
        XCTAssertEqual(tile.decode(small)?.cgImage?.width, 16)
        XCTAssertNil(tile.decode(Data()))
        XCTAssertNil(tile.decode(Data("not an image".utf8)))
        XCTAssertNil(tile.decode(Data(repeating: 0, count: ProductImageRequest.byteLimit + 1)))
    }

    func testMemoryLifetimeHonorsOriginDirectivesAndAge() throws {
        let url = try request("control").url
        func lifetime(_ raw: String) throws -> TimeInterval {
            let response = try XCTUnwrap(HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil,
                                                         headerFields: ["Cache-Control": raw, "Age": "5"]))
            return ProductImageRequest.lifetime(response)
        }
        for raw in ["max-age=0", "public, max-age=4", "NO-STORE", "no-cache", "private", "max-age=x"] {
            XCTAssertEqual(try lifetime(raw), 0, raw)
        }
        XCTAssertEqual(try lifetime("public, max-age=60"), 55)
        XCTAssertLessThanOrEqual(try lifetime("public, max-age=3600"), 300)
    }

    func testSmallMemoryBudgetEvictsLeastRecentlyUsedAndClearAlsoEmptiesDecodedCache() async throws {
        let sample = image()
        let source = try XCTUnwrap(sample.cgImage)
        let limit = 2 * source.height * source.bytesPerRow
        let loader = ProductImageLoader(cache: cache, memoryLimit: limit) { _ in
            ProductImageResult(image: sample, lifetime: 60)
        }
        let first = try request("a")
        let second = try request("b")
        let third = try request("c")
        _ = await loader.image(for: first)
        _ = await loader.image(for: second)
        XCTAssertTrue(loader.cached(first) === sample)
        _ = await loader.image(for: third)
        XCTAssertNil(loader.cached(second))
        XCTAssertNotNil(loader.cached(first))
        XCTAssertNotNil(loader.cached(third))
        XCTAssertLessThanOrEqual(loader.memoryBytes, limit)
        XCTAssertNil(loader.cached(try request("a", pixels: 500)))
        loader.clear()
        XCTAssertEqual(loader.memoryBytes, 0)
        XCTAssertNil(loader.cached(first))
    }

    func testOverlappingRequestsCoalesceAndCancellingOneSubscriberPreservesOther() async throws {
        let barrier = ImageBarrier()
        let sample = image()
        let loader = ProductImageLoader(cache: cache, memoryLimit: 65536) { _ in
            await barrier.wait()
            return ProductImageResult(image: sample, lifetime: 60)
        }
        let item = try request("overlap")
        let first = Task { await loader.image(for: item) }
        await barrier.entered()
        let second = Task { await loader.image(for: item) }
        await Task.yield()
        first.cancel()
        await barrier.release()
        let value = await second.value
        _ = await first.value
        XCTAssertTrue(value === sample)
        let count = await barrier.count
        XCTAssertEqual(count, 1)
        XCTAssertTrue(loader.cached(try request("overlap", pixels: 100)) === sample)
    }

    func testReplacingTransportWhileWorkersAreQueuedKeepsLastSessionUsable() async throws {
        let loader = ProductImageLoader(cache: cache, memoryLimit: 65536) { _ in
            XCTFail("不应回到原始下载闭包")
            return nil
        }
        let request = try request("session")
        loader.configure(protocolClasses: [LocalImageProtocol.self])
        for _ in 0..<40 {
            let job = Task { await loader.image(for: request) }
            await Task.yield()
            await Task.yield()
            loader.configure(protocolClasses: [LocalImageProtocol.self])
            _ = await job.value
            XCTAssertEqual(loader.memoryBytes, 0)
        }
        let last = await loader.image(for: request)
        XCTAssertEqual(last?.size.width, 16)
        XCTAssertNotNil(loader.cached(request))
    }

    func testCallerReceivesUncachedPictureForThisPresentationOnly() async throws {
        let sample = image(64, 32)
        let loader = ProductImageLoader(cache: cache, memoryLimit: 65536) { _ in
            ProductImageResult(image: sample, lifetime: 0)
        }
        let request = try request("one-use")
        let picture = await loader.picture(request.url, pixels: 300)
        XCTAssertTrue(picture === sample)
        XCTAssertNil(loader.cached(request))
        XCTAssertEqual(loader.memoryBytes, 0)
    }

    func testClearingDuringDownloadDoesNotRepopulateAndNoStoreIsNeverRetained() async throws {
        let sample = image()
        let barrier = ImageBarrier()
        let loader = ProductImageLoader(cache: cache, memoryLimit: 65536) { _ in
            await barrier.wait()
            return ProductImageResult(image: sample, lifetime: 60)
        }
        let item = try request("inflight")
        let first = Task { await loader.image(for: item) }
        await barrier.entered()
        loader.clear()
        await barrier.release()
        let cancelled = await first.value
        XCTAssertNil(cancelled)
        XCTAssertNil(loader.cached(item))
        let temporary = ProductImageLoader(cache: cache, memoryLimit: 65536) { _ in
            ProductImageResult(image: sample, lifetime: 0)
        }
        let value = await temporary.image(for: item)
        XCTAssertTrue(value === sample)
        XCTAssertNil(temporary.cached(item))
    }
}

private actor ImageBarrier {
    private var held: [CheckedContinuation<Void, Never>] = []
    private var listeners: [CheckedContinuation<Void, Never>] = []
    private var open = false
    private(set) var count = 0

    func wait() async {
        count += 1
        for listener in listeners {
            listener.resume()
        }
        listeners.removeAll()
        if !open {
            await withCheckedContinuation { held.append($0) }
        }
    }

    func entered() async {
        if count < 1 {
            await withCheckedContinuation { listeners.append($0) }
        }
    }

    func release() {
        open = true
        for wait in held {
            wait.resume()
        }
        held.removeAll()
    }
}

private final class LocalImageProtocol: URLProtocol {
    override static func canInit(with _: URLRequest) -> Bool {
        true
    }

    override static func canonicalRequest(for request: URLRequest) -> URLRequest {
        request
    }

    override func startLoading() {
        guard let url = request.url,
              let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil,
                                             headerFields: ["Content-Type": "image/png"]) else {
            client?.urlProtocol(self, didFailWithError: URLError(.badURL))
            return
        }
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        let pixels = CGSize(width: 16, height: 16)
        let data = UIGraphicsImageRenderer(size: pixels, format: format).pngData { context in
            UIColor.green.setFill()
            context.fill(CGRect(origin: .zero, size: pixels))
        }
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: data)
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}
