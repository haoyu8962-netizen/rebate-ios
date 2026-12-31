import CryptoKit
import Foundation
import XCTest

typealias VectorObject = [String: Any]

/// 链接形态表的两份三端共用向量，都是原样文件，测试不改写：specs/link-pattern-vectors.json（path_patterns 写法与真实规则表）、
/// 契约快照里的 external-navigation.vectors.json（由 contract.lock 锁定）。
enum LinkPatternVectors {
    static let patternsFile = "specs/link-pattern-vectors.json"
    static let navigationFile = "contracts/snapshot/specs/external-navigation.vectors.json"
    static let realTable = "real_table"

    static func root(_ path: String) throws -> VectorObject {
        try XCTUnwrap(JSONSerialization.jsonObject(with: data(path)) as? VectorObject, "\(path)：根必须是对象")
    }

    /// 文件 sha256 的前 16 位：三个仓库逐字节相同，改了要三处一起改。
    static func sha16(_ path: String) throws -> String {
        let digest = try SHA256.hash(data: data(path))
        return String(digest.map { String(format: "%02x", $0) }.joined().prefix(16))
    }

    /// url_cases 的 table 键对应的规则表。
    static func table(_ name: String, in vectors: VectorObject) throws -> VectorObject {
        if name == realTable {
            return try value(vectors, realTable)
        }
        let supplements: VectorObject = try value(vectors, "supplement_tables")
        let entry: VectorObject = try value(supplements, name)
        return try value(entry, "table")
    }

    static func value<T>(_ object: VectorObject, _ key: String) throws -> T {
        try XCTUnwrap(object[key] as? T, "\(key) 缺失或类型不对")
    }

    private static func data(_ path: String) throws -> Data {
        var directory = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        while !FileManager.default.fileExists(atPath: directory.appendingPathComponent("contract.lock").path) {
            let parent = directory.deletingLastPathComponent()
            guard parent.path != directory.path else { throw CocoaError(.fileNoSuchFile) }
            directory = parent
        }
        return try Data(contentsOf: directory.appendingPathComponent(path))
    }
}
