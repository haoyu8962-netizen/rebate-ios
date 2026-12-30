#if DEBUG && !STAGING && targetEnvironment(simulator)
@testable import Couli
import Foundation
import XCTest

/// APP-04 的选择器边界。只创建参数与 URL，绝不加载网页或触发相册授权。
@MainActor
final class DebugPhotoSelectionTests: XCTestCase {
    private let sample = "media.saveImage/normal"
    private let mode = "-CouliBridgeConformance"
    private let offline = "-CouliConformanceOffline"
    private let probe = "-CouliConformanceProbe"
    private let cases = "-CouliConformanceCases"
    private let host = "-CouliConformanceHost"
    private let interactive = "-CouliConformanceInteractive"
    private let photo = "-CouliConformancePhoto"

    func testBothHostsAllowExactlyTheSixLocalPhotoScenarios() throws {
        let base = try XCTUnwrap(DebugBridgeConformance.pageURL)
        XCTAssertEqual(base.absoluteString, "http://127.0.0.1:8789/conformance/")
        for name in ["standalone", "overlay"] {
            for kind in ["granted", "partial", "failed", "denied", "cancelled", "closing"] {
                let args = launch(name, kind)
                try assertQuery(args, base: base, expected: [
                    "cases": sample, "host": name, "interaction": "ios", "photo": kind,
                ])
            }
        }
    }

    func testRemovingFakeLoginServerRefusesPhotoInteractionOnBothHosts() throws {
        let base = try XCTUnwrap(DebugBridgeConformance.pageURL)
        let flag = "-CouliFakeLoginServer"
        for name in ["standalone", "overlay"] {
            let args = launch(name)
            XCTAssertEqual(args.filter { $0 == flag }.count, 1)
            let missing = args.filter { $0 != flag }
            XCTAssertNil(DebugConformanceSelection(arguments: missing).photo)
            try assertNotInteractive(missing, base: base)
        }
    }

    func testRepeatingFakeLoginServerRefusesPhotoInteractionOnBothHosts() throws {
        let base = try XCTUnwrap(DebugBridgeConformance.pageURL)
        let flag = "-CouliFakeLoginServer"
        for name in ["standalone", "overlay"] {
            let args = launch(name)
            for repeated in [[flag] + args, args + [flag]] {
                XCTAssertEqual(repeated.filter { $0 == flag }.count, 2)
                XCTAssertNil(DebugConformanceSelection(arguments: repeated).photo)
                try assertNotInteractive(repeated, base: base)
            }
        }
    }

    func testEachRequiredSwitchAndValueMustBeExplicit() throws {
        let base = try XCTUnwrap(DebugBridgeConformance.pageURL)
        for name in ["standalone", "overlay"] {
            let args = launch(name)
            for flag in [offline, interactive] {
                try assertNotInteractive(args.filter { $0 != flag }, base: base)
            }
            for key in [mode, probe, cases, host, photo] {
                let index = try XCTUnwrap(args.firstIndex(of: key))
                var missing = args
                missing.removeSubrange(index...(index + 1))
                try assertNotInteractive(missing, base: base)
                var noValue = args
                noValue.remove(at: index + 1)
                try assertNotInteractive(noValue, base: base)
                try assertNotInteractive(missing + [key], base: base)
            }
        }
    }

    func testOrdinaryCaseSplittingAndHostDefaultsCannotEnablePhotoMode() throws {
        let base = try XCTUnwrap(DebugBridgeConformance.pageURL)
        let invalid: [(String, [String])] = [
            (mode, ["", "guest", "logged_in ", "LOGGED_IN"]),
            (probe, ["", "remote", "LOCAL", " local"]),
            (host, ["", "default", "Overlay", "standalone,overlay", "overlay "]),
            (photo, ["", "allow", "Granted", "granted ", "granted,denied", "partial,partial", "failed&photo=closing"]),
            (cases, [
                "", "app.getEnv/normal", "media.saveImage/negative", "media.saveimage/normal",
                sample + ",app.getEnv/normal", "app.getEnv/normal," + sample, sample + "," + sample,
                "," + sample, sample + ",", sample + "\n", sample + "&interaction=ios",
            ]),
        ]
        for (key, values) in invalid {
            for value in values {
                var args = launch()
                let index = try XCTUnwrap(args.firstIndex(of: key))
                args[index + 1] = value
                try assertNotInteractive(args, base: base)
            }
        }
    }

    func testRepeatedOptionsNeverChooseFirstOrLastForInteractiveMode() throws {
        let base = try XCTUnwrap(DebugBridgeConformance.pageURL)
        let args = launch()
        for flag in [offline, interactive] {
            try assertNotInteractive(args + [flag], base: base)
        }
        let conflicts = [
            (mode, "guest"), (probe, "remote"), (cases, "app.getEnv/normal"),
            (host, "overlay"), (photo, "denied"),
        ]
        for (key, alternate) in conflicts {
            let index = try XCTUnwrap(args.firstIndex(of: key))
            try assertNotInteractive([key, alternate] + args, base: base)
            try assertNotInteractive(args + [key, alternate], base: base)
            try assertNotInteractive(args + [key, args[index + 1]], base: base)
            try assertNotInteractive(args + [key], base: base)
        }
    }

    func testOnlyTheExactUnmodifiedLocalPageCanReceivePhotoParameters() throws {
        let base = try XCTUnwrap(DebugBridgeConformance.pageURL)
        let address = base.absoluteString
        let candidates = [
            "https://127.0.0.1:8789/conformance/", "http://localhost:8789/conformance/",
            "http://127.0.0.1:8790/conformance/", "http://127.0.0.1/conformance/",
            "http://example.invalid:8789/conformance/", "http://sample@127.0.0.1:8789/conformance/",
            String(address.dropLast()), address + "index.html", address + "?cases=" + sample,
            address + "#local", address + "?host=overlay", address + "extra/",
        ]
        for candidate in candidates {
            let changed = try XCTUnwrap(URL(string: candidate))
            XCTAssertNotEqual(changed.absoluteString, address)
            try assertNotInteractive(launch(), base: changed)
        }
    }

    func testOrdinaryBatchesKeepTheirCasesAndDoNotRequestSimulatedConsent() throws {
        let base = try XCTUnwrap(DebugBridgeConformance.pageURL)
        let guest = "auth.getUser/negative/logged_out"
        let normal = "app.getEnv/normal"
        let batch = [mode, "guest", offline, probe, "local", cases, [guest, normal].joined(separator: ",")]
        let selected = [normal, guest].joined(separator: ",")
        try assertQuery(batch, base: base, expected: ["cases": selected, "host": "standalone"])
        try assertQuery(batch + [host, "overlay"], base: base, expected: ["cases": selected, "host": "overlay"])
        // 旧批次也会单独跑保存图片的未点击反例。仅有 case 名不能将它变成可模拟授权的入口。
        for name in ["standalone", "overlay"] {
            let args = launch(name)
            let end = try XCTUnwrap(args.firstIndex(of: interactive))
            try assertQuery(Array(args[..<end]), base: base, expected: ["cases": sample, "host": name])
        }
        XCTAssertEqual(DebugConformanceSelection(arguments: []).target(base), base)
    }

    private func launch(_ name: String = "standalone", _ kind: String = "granted") -> [String] {
        [
            "-CouliPrivacyPreset", "consented", "-CouliUpdateScenario", "normal", "-CouliFakeLoginServer",
            mode, "logged_in", offline, probe, "local", cases, sample, host, name, interactive, photo, kind,
        ]
    }

    private func assertQuery(_ args: [String], base: URL, expected: [String: String],
                             file: StaticString = #filePath, line: UInt = #line) throws {
        let target = DebugConformanceSelection(arguments: args).target(base)
        var parts = try XCTUnwrap(URLComponents(url: target, resolvingAgainstBaseURL: false))
        let items = try XCTUnwrap(parts.queryItems)
        // 比较完整键集合，同时拦下重复项、无值项、额外项，不限定查询项顺序。
        XCTAssertEqual(items.map(\.name).sorted(), expected.keys.sorted(), "\(args)", file: file, line: line)
        for (name, value) in expected {
            let matches = items.filter { $0.name == name }
            XCTAssertEqual(matches.count, 1, "\(name) \(args)", file: file, line: line)
            XCTAssertEqual(matches.first?.value, value, "\(name) \(args)", file: file, line: line)
        }
        parts.percentEncodedQuery = nil
        XCTAssertEqual(parts.url?.absoluteString, base.absoluteString, file: file, line: line)
    }

    private func assertNotInteractive(_ args: [String], base: URL,
                                      file: StaticString = #filePath, line: UInt = #line) throws {
        let target = DebugConformanceSelection(arguments: args).target(base)
        let parts = try XCTUnwrap(URLComponents(url: target, resolvingAgainstBaseURL: false))
        let keys = (parts.queryItems ?? []).map(\.name)
        XCTAssertFalse(keys.contains("photo"), "\(target) \(args)", file: file, line: line)
        XCTAssertFalse(keys.contains("interaction"), "\(target) \(args)", file: file, line: line)
    }
}
#endif
