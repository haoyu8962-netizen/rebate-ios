@testable import Couli
import Foundation
import MeCore
import XCTest

final class CopyFileTransferTests: XCTestCase {
    private let manager = FileManager.default

    func testUsesIsolatedSessionWithoutStoredCredentialsOrCache() {
        let config = CopyFileTransfer.configuration()
        XCTAssertFalse(config.httpShouldSetCookies)
        XCTAssertNil(config.httpCookieStorage)
        XCTAssertNil(config.urlCredentialStorage)
        XCTAssertNil(config.urlCache)
        XCTAssertEqual(config.requestCachePolicy, .reloadIgnoringLocalCacheData)
    }

    func testArchiveMovesIntoPrivateFolderAndIsRemovedOnDismissal() throws {
        let temp = try source(Array(XCTUnwrap(Data(base64Encoded: DebugCopyFile.zip))))
        defer { try? manager.removeItem(at: temp) }
        let file = try CopyFileTransfer.prepare(temp)
        XCTAssertFalse(manager.fileExists(atPath: temp.path))
        XCTAssertTrue(manager.fileExists(atPath: file.local.path))
        XCTAssertEqual(file.local.pathExtension, "zip")
        XCTAssertNotEqual(file.local.lastPathComponent, temp.lastPathComponent)
        XCTAssertTrue(try XCTUnwrap(CopyExportFile.folder.resourceValues(forKeys: [.isExcludedFromBackupKey])
                .isExcludedFromBackup))
        XCTAssertEqual(CopyFileTransfer.protection[.protectionKey] as? FileProtectionType, .complete)
        // 模拟器文件系统不回报设备数据保护等级。真机还需在交付给文件选择器之前回读确认。
        #if !targetEnvironment(simulator)
        let attributes = try manager.attributesOfItem(atPath: file.local.path)
        XCTAssertEqual(attributes[.protectionKey] as? FileProtectionType, .complete)
        #endif
        file.discard()
        file.discard()
        XCTAssertFalse(manager.fileExists(atPath: file.local.path))
    }

    func testRejectsTruncationAndAccidentallyUnencryptedEntries() throws {
        let valid = try XCTUnwrap(Data(base64Encoded: DebugCopyFile.zip))
        let local = try XCTUnwrap(valid.range(of: Data([0x50, 0x4B, 3, 4]), options: .backwards)?.lowerBound)
        XCTAssertGreaterThan(local, 0)
        let central = try XCTUnwrap(valid.range(of: Data([0x50, 0x4B, 1, 2]), options: .backwards)?.lowerBound)
        var clear = valid
        clear[local + 6] = 0
        clear[central + 8] = 0
        var wrong = valid
        wrong[local + 8] = 0
        wrong[central + 10] = 0
        for bytes in [clear, wrong, valid.dropLast(), valid.prefix(30)] {
            let temp = try source(Array(bytes))
            defer { try? manager.removeItem(at: temp) }
            XCTAssertThrowsError(try CopyFileTransfer.prepare(temp))
        }
    }

    func testHTMLOrEmptyResponseNeverOfferedForSaving() throws {
        for bytes in [Array("<html>unavailable</html>".utf8), [0x50, 0x4B], []] {
            let temp = try source(bytes)
            defer { try? manager.removeItem(at: temp) }
            XCTAssertThrowsError(try CopyFileTransfer.prepare(temp))
        }
    }

    func testStartupCleanupOnlyOwnsCopyArchivesAndNeverFollowsLinks() throws {
        try manager.createDirectory(at: CopyExportFile.folder, withIntermediateDirectories: true)
        let inside = CopyExportFile.destination()
        let external = try source([1])
        let local = CopyExportFile.folder.appendingPathComponent("other-" + UUID().uuidString + ".zip")
        let link = CopyExportFile.destination()
        defer {
            for file in [inside, external, local, link] {
                try? manager.removeItem(at: file)
            }
        }
        try Data([1]).write(to: inside)
        try Data([1]).write(to: local)
        try manager.createSymbolicLink(at: link, withDestinationURL: external)
        XCTAssertNil(CopyExportFile(local: external))
        XCTAssertNil(CopyExportFile(local: local))
        XCTAssertNil(CopyExportFile(local: link))
        CopyFileTransfer.removeLeftovers()
        XCTAssertFalse(manager.fileExists(atPath: inside.path))
        for file in [external, local, link] {
            XCTAssertTrue(manager.fileExists(atPath: file.path))
        }
    }

    private func source(_ bytes: [UInt8]) throws -> URL {
        let source = manager.temporaryDirectory.appendingPathComponent(CopyExportFile.destination().lastPathComponent)
        try Data(bytes).write(to: source, options: .withoutOverwriting)
        return source
    }
}
