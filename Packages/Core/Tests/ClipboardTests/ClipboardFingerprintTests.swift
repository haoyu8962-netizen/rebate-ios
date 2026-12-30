@testable import Clipboard
import Foundation
import XCTest

final class ClipboardFingerprintTests: XCTestCase {
    typealias Row = SharedClipboard.Row

    func testSharedFingerprintsUseOriginalBytes() throws {
        let cases = try XCTUnwrap(try SharedClipboard.load("clipboard-candidates")["fingerprint"] as? [Row])
        XCTAssertEqual(cases.count, 5)
        for row in cases {
            let expected = try XCTUnwrap(row["expect"] as? Row)
            let text = try XCTUnwrap(row["text"] as? String)
            let fingerprint = try XCTUnwrap(try ClipboardFingerprint(salt(row)))
            let value = fingerprint.hash(text)
            XCTAssertEqual(value, expected["hex"] as? String)
            XCTAssertEqual(fingerprint.saltID, expected["saltId"] as? String)
            XCTAssertEqual(value != ClipboardText.sha256(text), expected["notPlainSha256"] as? Bool)
        }
    }

    private func salt(_ row: Row) throws -> Data {
        var hex = try XCTUnwrap(row["saltHex"] as? String)
        var result = Data()
        while !hex.isEmpty {
            result.append(try XCTUnwrap(UInt8(hex.prefix(2), radix: 16)))
            hex.removeFirst(2)
        }
        return result
    }

    func testRecordRotationWithdrawalAndLastTen() throws {
        let cases = try XCTUnwrap(try SharedClipboard.load("clipboard-candidates")["records"] as? [Row])
        XCTAssertEqual(cases.count, 5)
        for row in cases {
            let rig = Records()
            let name = try XCTUnwrap(row["name"] as? String)
            for step in try XCTUnwrap(row["steps"] as? [Row]) {
                try perform(step, rig, name)
            }
        }
    }

    private func perform(_ step: Row, _ rig: Records, _ name: String) throws {
        let op = try XCTUnwrap(step["op"] as? String)
        let text = step["text"] as? String ?? ""
        let ok = step["expectOk"] as? Bool
        let expected = step["expect"] as? Bool
        switch op {
        case "recordWrite": XCTAssertEqual(rig.ledger.record(text), ok, name)
        case "checkWrite": XCTAssertEqual(rig.ledger.contains(text), expected, name)
        case "recordPrompt":
            let hash = rig.book.digest(text, create: true)
            XCTAssertEqual(hash.map(rig.history.record) ?? false, ok, name)
        case "checkPrompt":
            XCTAssertEqual(rig.book.wasPrompted(text, history: rig.history), expected, name)
        case "withdraw": XCTAssertEqual((try? rig.book.withdraw()) != nil, ok, name)
        default:
            try performStorage(op, step, rig, name)
        }
    }

    private func performStorage(_ op: String, _ step: Row, _ rig: Records, _ name: String) throws {
        let expected = step["expect"] as? Bool
        switch op {
        case "clock": rig.now = try XCTUnwrap(step["nowMs"] as? Int64)
        case "setSalt": try rig.storage.clipboardSalt.saveSalt(salt(step))
        case "nextRandomSalt": rig.next = try salt(step)
        case "saltPresent": XCTAssertEqual(try rig.storage.clipboardSalt.loadSalt() != nil, expected, name)
        case "failSalt": rig.storage.secret.failed = true
        case "storeHas": XCTAssertTrue(try rig.storage.dump.contains(XCTUnwrap(step["hex"] as? String)), name)
        case "storeLacks":
            for part in try XCTUnwrap(step["fragments"] as? [String]) {
                XCTAssertFalse(rig.storage.dump.contains(part), name)
            }
        default: XCTFail(name + " 未识别的存储操作 " + op)
        }
    }

    func testLegacyCleanupNeedsNoSecretAndWithdrawalCanRetryAfterFailure() throws {
        let rig = Records()
        for key in ["self_written", "prompted", "invite_prompted"] {
            try rig.storage.write(key, "legacy")
        }
        try rig.book.removeLegacyRecords()
        XCTAssertTrue(rig.storage.dump.isEmpty)
        XCTAssertNil(try rig.storage.clipboardSalt.loadSalt())
        let text = "test"
        rig.next = Data(repeating: 1, count: 32)
        XCTAssertTrue(rig.ledger.record(text))
        rig.storage.secret.failed = true
        XCTAssertThrowsError(try rig.book.withdraw())
        XCTAssertTrue(rig.storage.dump.isEmpty, "删盐失败仍清记录")
        XCTAssertFalse(rig.ledger.contains(text))
        rig.storage.secret.failed = false
        try rig.book.withdraw()
        XCTAssertNil(try rig.storage.clipboardSalt.loadSalt())
        rig.next = Data(repeating: 2, count: 32)
        XCTAssertTrue(rig.ledger.record(text))
        rig.storage.failWrites = true
        XCTAssertThrowsError(try rig.book.withdraw())
        XCTAssertNil(try rig.storage.clipboardSalt.loadSalt(), "普通记录删失败时盐已先删")
        XCTAssertFalse(rig.ledger.contains(text))
        rig.storage.failWrites = false
        try rig.book.withdraw()
        XCTAssertTrue(rig.storage.dump.isEmpty)
    }

    func testSharedInvitationDedupDecisions() throws {
        let root = try SharedClipboard.load()
        let group = try XCTUnwrap(root["manualPasteInviteDedup"] as? Row)
        let cases = try XCTUnwrap(group["decide"] as? [Row])
        XCTAssertEqual(cases.count, 29)
        for row in cases {
            let context = try XCTUnwrap(row["context"] as? Row)
            let expected = try XCTUnwrap(row["expect"] as? Row)
            let name = try XCTUnwrap(row["name"] as? String)
            let available = try XCTUnwrap(context["saltAvailable"] as? Bool)
            let text = try XCTUnwrap(row["text"] as? String)
            let manual = row["kind"] as? String == "manual"
            let written = try XCTUnwrap(context["selfWritten"] as? [String])
            let stamps = try XCTUnwrap(context["prompted"] as? [Row])
            let fp = try XCTUnwrap(ClipboardFingerprint(Data(repeating: 1, count: 32)))
            let key = available ? fp.hash(text) : nil
            let decision = InviteDedupDecision.decide(
                manual: manual, entry: row["entry"] as? String, fingerprint: key,
                selfWritten: { hash in
                    XCTAssertTrue(available && !manual, name)
                    return written.map(fp.hash).contains(hash)
                }, recentlyPrompted: { hash in
                    XCTAssertTrue(available, name)
                    return stamps.contains { item in
                        guard let raw = item["text"] as? String, let ago = item["agoMs"] as? Int64 else {
                            XCTFail(name)
                            return false
                        }
                        return fp.hash(raw) == hash && ClipboardClassifier.withinWindow(ago)
                    }
                }
            )
            XCTAssertEqual(decision.show, expected["show"] as? Bool, name)
            XCTAssertEqual(decision.record, expected["record"] as? Bool, name)
            XCTAssertEqual(decision.reasonRaw, expected["reasonRaw"] as? String, name)
        }
    }
}

private final class Records {
    var now: Int64 = 0
    var next = Data()
    let storage = FingerprintStorage()
    lazy var book = ClipboardFingerprints(
        store: storage,
        salt: storage.clipboardSalt,
        random: { [unowned self] in next }
    )
    lazy var ledger = ClipboardWriteLedger(store: storage, fingerprints: book)
    lazy var history = PromptHistory(clock: { [unowned self] in now }, store: storage, category: .invite)
}

private final class FingerprintStorage: ClipboardHashStore {
    let secret = TestSalt()
    var clipboardSalt: any ClipboardSaltStore {
        secret
    }

    private var values: [String: String] = [:]
    var failWrites = false
    var dump: String {
        values.values.joined(separator: "|")
    }

    func read(_ key: String) -> String? {
        values[key]
    }

    func write(_ key: String, _ value: String?) throws {
        if failWrites {
            throw ClipboardStoreError.writeFailed
        }
        values[key] = value
    }
}

private final class TestSalt: ClipboardSaltStore, @unchecked Sendable {
    var failed = false
    var salt: Data?

    func loadSalt() throws -> Data? {
        if failed {
            throw ClipboardStoreError.writeFailed
        }
        return salt
    }

    func saveSalt(_ data: Data) throws {
        if failed {
            throw ClipboardStoreError.writeFailed
        }
        salt = data
    }

    func eraseSalt() throws {
        if failed {
            throw ClipboardStoreError.writeFailed
        }
        salt = nil
    }
}
