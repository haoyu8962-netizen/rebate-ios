import BridgeHost
import ClientCore
@testable import Couli
import Foundation
import Router
import Trade
import Web
import WebKit
import XCTest

@MainActor
final class AppBridgeImageTests: XCTestCase {
    func testOnlyConfiguredHTTPSAndNoPartialAllow() {
        func targets(_ raw: [String]) -> [URL]? {
            AppBridgeServices.targets(raw, domains: ["s.couli.invalid"], origins: ["https://h5.couli.invalid"])
        }
        let first = "https://s.couli.invalid/first.png"
        let second = "https://h5.couli.invalid/second.png"
        XCTAssertEqual(targets([first, second])?.map(\.absoluteString), [first, second])
        XCTAssertNil(targets([]))
        for other in ["https://elsewhere.invalid/second.png", "https://x.h5.couli.invalid/second.png",
                      "https://user@h5.couli.invalid/path", "http://h5.couli.invalid/i",
                      "https://h5.couli.invalid:8443/x"] {
            XCTAssertNil(targets([first, other]))
        }
    }

    func testAlwaysPreservesSummaryAndNeverMarksZeroAsSuccess() {
        let cases: [([ShareImageResult], Int)] = [
            ([.saved], 0), ([.saved, .failed(.downloadFailed)], 0), ([.failed(.permissionDenied)], 90004),
            ([.saved, .cancelled], 90004), ([.cancelled], 90004), ([.failed(.timeout)], 90003), (
                [.failed(.decodeFailed)],
                90500
            ),
        ]
        for (items, code) in cases {
            let report = ShareImageReport(items)
            let result = AppBridgeServices.result(report)
            XCTAssertEqual(result.code, code)
            XCTAssertEqual(result.data?["succeeded"] as? Int, report.succeeded)
            XCTAssertEqual((result.data?["items"] as? [[String: Any]])?.count, items.count)
        }
    }

    func testPresentationBoundToContainerAndEachDocument() throws {
        let preview = WebImagePreview()
        let id = UUID()
        let urls = [try XCTUnwrap(URL(string: "https://h5.couli.invalid/image.png"))]
        XCTAssertEqual(preview.open(container: id, urls: urls, index: 2).code, 90002)
        XCTAssertEqual(preview.open(container: id, urls: urls, index: 0).code, 0)
        let ticket = try XCTUnwrap(preview.active?.id)
        XCTAssertEqual(preview.open(container: UUID(), urls: urls, index: 0).code, 90500)
        preview.close(container: UUID())
        XCTAssertNotNil(preview.active)
        preview.close(container: id)
        XCTAssertNil(preview.active)
        XCTAssertEqual(preview.open(container: id, urls: urls, index: 0).code, 0)
        preview.close(container: id, ticket: ticket)
        XCTAssertNotNil(preview.active)
        preview.close(container: id)
        XCTAssertNil(preview.active)
    }
}

extension BridgeDisabledMethodsWebTests {
    func testSignedDocumentCanPreviewAndTeardownClosesIt() async throws {
        let app = makeSigned()
        try await setConfig(app, disabled: [])
        let web = await readyWeb(app)
        app.router.open(RouteRequest(route: "Help", from: .inApp))
        let container = try XCTUnwrap(app.router.path.last?.id)
        let controller = web.makeTrustedController(
            url: nil,
            fromForceUpdatePage: false,
            container: container,
            onClose: {}
        )
        let view = controller.webView
        let window = host(view)
        defer { window.isHidden = true }
        let origin = DisabledMethodsFixture.origin
        let base = try XCTUnwrap(URL(string: origin + "/preview"))
        view.loadHTMLString("<!doctype html><title>Images</title>", baseURL: base)
        await waitUntil("图片测试文档") { !view.isLoading && view.url == base }
        let call = """
        return await window.__REBATE_BRIDGE__.postMessage({
          v:1,id:'page-image',method:'media.previewImage',
          params:{urls:['\(origin)/i.png','\(origin)/j.png'],index:1}
        });
        """
        let result = try await view.callAsyncJavaScript(call, arguments: [:], in: nil, contentWorld: .page)
        XCTAssertEqual((result as? [String: Any])?["code"] as? Int, 0)
        XCTAssertEqual(web.imagePreview.active?.index, 1)
        XCTAssertEqual(web.imagePreview.active?.container, container)
        XCTAssertNil(web.permissions.rationale)
        controller.teardown()
        XCTAssertNil(web.imagePreview.active)
    }

    func testImageBatchReturnsSummaryAndWillNotWriteFromCoveredPage() async throws {
        let app = makeSigned()
        try await setConfig(app, disabled: [])
        let web = makeWeb(app)
        app.router.open(RouteRequest(route: "Help", from: .inApp))
        let id = try XCTUnwrap(app.router.path.last?.id)
        let services = AppBridgeServices(web: web, container: id)
        var writes = 0
        web.photoWriter = SharePhotoWriter(ask: { _ in
            PermissionResult(permission: "photos", resultRaw: PermissionResultRaw.granted)
        }, fetch: { url, _ in
            if url.lastPathComponent == "j.png" {
                throw ShareImageIssue.timeout
            }
            return Data([1])
        }, write: { _ in
            writes += 1
            return .saved
        })
        let urls = ["i.png", "j.png", "k.png"].map { DisabledMethodsFixture.origin + "/" + $0 }
        let report = await services.saveImages(urls) { true }
        XCTAssertEqual(report.code, 0)
        XCTAssertEqual(report.data?["succeeded"] as? Int, 2)
        XCTAssertEqual(report.data?["failed"] as? Int, 1)
        XCTAssertEqual(writes, 2)
        app.router.open(RouteRequest(route: "Settings", from: .inApp))
        let invalid = await services.saveImages(urls) { true }
        XCTAssertNotEqual(invalid.code, 0)
        XCTAssertEqual(writes, 2)
    }
}
