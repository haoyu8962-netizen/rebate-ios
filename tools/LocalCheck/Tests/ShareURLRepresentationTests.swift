import Foundation
@testable import LocalCheck
import XCTest

/// 只改变一个附件的表示。混合分享的另两个附件和原有标记保持不变。
@MainActor
final class ShareURLRepresentationTests: XCTestCase {
    private let marker = "com.couli.localchecks.fixture"
    private let url = "public.url"
    private let foreign = "https://outside.invalid/example"

    func testExactSystemRepresentationIsEquivalentToOriginalURLBytes() async throws {
        for platform in ["taobao", "jd", "pdd", "douyin"] {
            for kind in ["url", "mixed"] {
                let id = "share.\(platform).\(kind)"
                let part = try await fixture(id, type: url)
                let address = try XCTUnwrap(String(data: part.original, encoding: .utf8))
                let packet = try binary(envelope(address))
                XCTAssertNotEqual(part.original, packet)
                let record = await receive(part, replacing: packet)
                XCTAssertEqual(record, part.record, id)
                XCTAssertEqual(record?.details["url"], address, id)
            }
        }
    }

    func testSameMarkerCannotAuthorizeAnotherURLMoreKeysOrHiddenAddresses() async throws {
        for kind in ["url", "mixed"] {
            let part = try await fixture("share.taobao." + kind, type: url)
            let address = try XCTUnwrap(String(data: part.original, encoding: .utf8))
            let changed = String(address.dropLast()) + (address.hasSuffix("1") ? "2" : "1")
            let other = "https://second.invalid/extra"
            let empty = [String: String]()
            await reject(part, cases: [
                ("等长替换后的地址", try binary(envelope(changed))),
                ("其他地址", try binary(envelope(foreign))),
                ("非空的第二项", try binary([address, foreign, empty] as [Any])),
                ("附加的普通字段", try binary([address, "", ["extra": "unused"]] as [Any])),
                ("附加地址字段", try binary([address, "", ["url": foreign, "base": other]] as [Any])),
                ("末尾新增多项", try binary(envelope(address) + [foreign, other])),
                ("嵌套地址列表", try binary([address, "", ["list": [foreign, other]]] as [Any])),
                ("只含地址的数组", try binary([address])),
                ("类型错误的空集合", try binary([address, "", [String]()] as [Any])),
                ("字典包装", try binary(["URL": address])),
            ])
        }
    }

    func testURLBytesWithCorruptionOrAdditionalBytesFailAsAWhole() async throws {
        for kind in ["url", "mixed"] {
            let payload = try await fixture("share.taobao." + kind, type: url)
            let address = try XCTUnwrap(String(data: payload.original, encoding: .utf8))
            let packet = try binary(envelope(address))
            let xml = try PropertyListSerialization.data(fromPropertyList: envelope(address), format: .xml, options: 0)
            var damaged = packet
            damaged[0] = 0
            var nonCanonical = packet
            nonCanonical[packet.count - 32] ^= 1
            await reject(payload, cases: [
                ("末尾附加空字节的包", packet + Data([0])),
                ("末尾附加地址的包", packet + Data(foreign.utf8)),
                ("拼接的两个完整包", packet + packet),
                ("缺少末字节的包", Data(packet.dropLast())),
                ("只有头部和部分数据的包", Data(packet.prefix(packet.count / 2))),
                ("头部损坏的包", damaged),
                ("仅改变尾部保留字节的包", nonCanonical),
                ("XML 包装", xml),
                ("JSON 包装", try JSONSerialization.data(withJSONObject: envelope(address))),
                ("原文尾随字节", payload.original + Data([0])),
            ])
        }
    }

    func testURLWrapperDoesNotAuthorizeAnotherAttachmentType() async throws {
        let urlPart = try await fixture("share.taobao.mixed", type: url)
        let address = try XCTUnwrap(String(data: urlPart.original, encoding: .utf8))
        let packet = try binary(envelope(address))
        for type in ["public.utf8-plain-text", "public.png", "public.data", "public.file-url"] {
            let result = await receive(urlPart, replacing: packet, as: type)
            XCTAssertNil(result, "URL 的标记不能替换附件类型为 \(type)")
        }
        for (kind, type) in [("text", "public.utf8-plain-text"), ("image", "public.png"),
                             ("mixed", "public.utf8-plain-text"), ("mixed", "public.png")] {
            let part = try await fixture("share.taobao." + kind, type: type)
            let result = await receive(part, replacing: packet)
            XCTAssertNil(result, "原有 \(type) 的标记不能授权同一平台的 URL 包")
            if let text = String(data: part.original, encoding: .utf8) {
                let wrappedText = await receive(part, replacing: try binary(envelope(text)))
                XCTAssertNil(wrappedText, "文字必须保留原始字节")
            }
        }
    }

    // 模拟器分享面板给 public.url 的完整表示。由独立对照构造，不能靠长度或某个子串命中。
    private func envelope(_ address: String) -> [Any] {
        [address, "", [String: String]()]
    }

    private struct Payload {
        let attachments: [NSItemProvider]
        let index: Int
        let type: String
        let tag: Data
        let original: Data
        let record: LabRecord
    }

    // 每组先用同一个标记和原始字节重新注册一次，排除因测试替身不完整导致的假拒收。
    private func fixture(_ id: String, type: String) async throws -> Payload {
        let parts = LabShare.providers(for: id)
        let index = try XCTUnwrap(parts.firstIndex { $0.registeredTypeIdentifiers.contains(type) })
        let tag = try await load(parts[index], type: marker)
        let data = try await load(parts[index], type: type)
        let baseline = await LabShare.receive(parts)
        let record = try XCTUnwrap(baseline, id)
        XCTAssertEqual(record.id, id)
        XCTAssertTrue(record.passed)
        let payload = Payload(attachments: parts, index: index, type: type, tag: tag, original: data, record: record)
        let copied = await receive(payload, replacing: data)
        XCTAssertEqual(copied, record, "保留标记且内容不变的测试对照组必须成功")
        return payload
    }

    private func receive(_ payload: Payload, replacing bytes: Data, as type: String? = nil) async -> LabRecord? {
        var parts = payload.attachments
        let part = NSItemProvider()
        for (uti, data) in [(marker, payload.tag), (type ?? payload.type, bytes)] {
            part.registerDataRepresentation(forTypeIdentifier: uti, visibility: .all) { @Sendable deliver in
                deliver(data, nil)
                return nil
            }
        }
        parts[payload.index] = part
        return await LabShare.receive(parts)
    }

    private func reject(_ payload: Payload, cases: [(String, Data)]) async {
        for (reason, data) in cases {
            let record = await receive(payload, replacing: data)
            XCTAssertNil(record, "\(payload.record.id) 不得接收\(reason)")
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

    private func binary(_ object: Any) throws -> Data {
        try PropertyListSerialization.data(fromPropertyList: object, format: .binary, options: 0)
    }
}
