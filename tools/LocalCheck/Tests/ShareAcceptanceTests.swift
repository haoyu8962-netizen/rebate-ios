import Foundation
@testable import LocalCheck
import UIKit
import XCTest

@MainActor
final class ShareAcceptanceTests: XCTestCase {
    private let marker = "com.couli.localchecks.fixture"
    private let text = "public.utf8-plain-text"
    private let url = "public.url"
    private let png = "public.png"

    func testFourPlatformsAndFourPayloadsUseTheirActualProviderBytes() async throws {
        let platforms = ["taobao", "jd", "pdd", "douyin"]
        let types = ["text": [text], "url": [url], "image": [png], "mixed": [text, url, png]]
        let records = await LabRunner.run(.share)
        XCTAssertEqual(records.count, platforms.count * types.count)
        for platform in platforms {
            for (kind, identifiers) in types {
                let id = "share.\(platform).\(kind)"
                let record = try XCTUnwrap(records.first { $0.id == id }, id)
                XCTAssertTrue(record.passed, id)
                XCTAssertEqual(record.page, .share, id)
                XCTAssertEqual(record.group, platform, id)
                XCTAssertEqual(record.details["kind"], kind, id)
                XCTAssertEqual(record.details["uti"], identifiers.joined(separator: ","), id)

                let parts = LabShare.providers(for: id)
                XCTAssertEqual(parts.count, identifiers.count, id)
                for (part, identifier) in zip(parts, identifiers) {
                    XCTAssertTrue(part.registeredTypeIdentifiers.contains(marker), id)
                    XCTAssertTrue(part.registeredTypeIdentifiers.contains(identifier), id)
                    let data = try await load(part, type: identifier)
                    try checkAttachment(data, type: identifier, record: record)
                }
                let received = await LabShare.receive(parts)
                XCTAssertEqual(received, record, id)
            }
        }
    }

    private func checkAttachment(_ data: Data, type: String, record: LabRecord) throws {
        switch type {
        case png:
            XCTAssertTrue(data.starts(with: [137, 80, 78, 71, 13, 10, 26, 10]))
            let image = try XCTUnwrap(UIImage(data: data)?.cgImage)
            XCTAssertEqual(record.details["width"], String(image.width))
            XCTAssertEqual(record.details["height"], String(image.height))
        case url:
            let raw = try XCTUnwrap(String(data: data, encoding: .utf8))
            let address = try XCTUnwrap(URLComponents(string: raw))
            XCTAssertEqual(address.scheme, "https")
            XCTAssertNotNil(address.host)
            XCTAssertEqual(record.details["url"], raw)
        case text:
            let raw = try XCTUnwrap(String(data: data, encoding: .utf8))
            XCTAssertFalse(raw.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            XCTAssertEqual(record.details["text"], raw)
        default:
            XCTFail("意外附件类型 \(type)")
        }
    }

    func testRejectsUnmarkedProviderBeforeRequestingItsBody() async {
        let unmarked = NSItemProvider()
        unmarked.registerDataRepresentation(forTypeIdentifier: text, visibility: .all) { @Sendable reply in
            XCTFail("不应请求无样例标记的正文")
            reply(Data("non-fixture".utf8), nil)
            return nil
        }
        let invalid = await LabShare.receive([unmarked])
        XCTAssertNil(invalid)
        XCTAssertTrue(LabShare.providers(for: "not-a-sample").isEmpty)
        let empty = await LabShare.receive([])
        XCTAssertNil(empty)
    }

    func testValidMarkerCannotAuthorizeModifiedTextURLOrImage() async throws {
        for (kind, type) in [("text", text), ("url", url), ("image", png)] {
            let original = try XCTUnwrap(LabShare.providers(for: "share.taobao." + kind).first)
            let tag = try await load(original, type: marker)
            let untrusted = NSItemProvider()
            register(untrusted, type: marker, data: tag)
            register(untrusted, type: type, data: Data("https://untrusted.invalid/changed".utf8))
            let tampered = await LabShare.receive([untrusted])
            XCTAssertNil(tampered, kind)

            let badMarker = NSItemProvider()
            register(badMarker, type: marker, data: Data("unknown".utf8))
            let payload = try await load(original, type: type)
            register(badMarker, type: type, data: payload)
            let unknown = await LabShare.receive([badMarker])
            XCTAssertNil(unknown, kind)
        }
    }

    func testMixedRequiresExactlyOneIntactSample() async throws {
        let mixed = LabShare.providers(for: "share.jd.mixed")
        let other = LabShare.providers(for: "share.pdd.mixed")
        let foreign = try XCTUnwrap(other.first)
        let first = try XCTUnwrap(mixed.first)
        let rest = Array(mixed.dropFirst())
        for parts in [rest, mixed + [foreign], [foreign] + rest, [first, first] + Array(rest.dropFirst())] {
            let received = await LabShare.receive(parts)
            XCTAssertNil(received)
        }
    }

    private func register(_ provider: NSItemProvider, type: String, data: Data) {
        provider.registerDataRepresentation(forTypeIdentifier: type, visibility: .all) { @Sendable reply in
            reply(data, nil)
            return nil
        }
    }

    private func load(_ provider: NSItemProvider, type: String) async throws -> Data {
        try await withCheckedThrowingContinuation { continuation in
            provider.loadDataRepresentation(forTypeIdentifier: type) { @Sendable data, error in
                if let data {
                    continuation.resume(returning: data)
                } else {
                    continuation.resume(throwing: error ?? CocoaError(.fileReadUnknown))
                }
            }
        }
    }
}
