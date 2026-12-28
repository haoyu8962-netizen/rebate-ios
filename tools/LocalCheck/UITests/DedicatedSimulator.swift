import XCTest

enum DedicatedSimulator {
    private struct Refused: LocalizedError {
        var errorDescription: String? {
            "UI 测试只能在凑狸专用模拟器运行。真机、设备名称缺失或不在许可名单时不启动。"
        }
    }

    static func validate(name: String?) throws {
        let allowed = ["Couli-1226-Test", "Couli 27 compatibility 1226", "Couli SE Binding QA"]
        guard let name, !name.isEmpty, allowed.contains(name) || name.hasPrefix("Couli LocalCheck") else {
            throw Refused()
        }
    }

    @MainActor
    static func launch(_ app: XCUIApplication, restarting: Bool = false) throws {
        #if targetEnvironment(simulator)
        try validate(name: ProcessInfo.processInfo.environment["SIMULATOR_DEVICE_NAME"])
        if restarting {
            app.terminate()
        }
        app.launch()
        #else
        throw Refused()
        #endif
    }
}

final class DedicatedSimulatorTests: XCTestCase {
    func testMissingUnknownAndNearMatchNamesAreRefused() {
        let disallowed: [String?] = [nil, "", "  ", "iPhone 17", "Couli-1226-Test-2", "Other Couli LocalCheck"]
        for name in disallowed {
            XCTAssertThrowsError(try DedicatedSimulator.validate(name: name))
        }
    }

    func testNamedDevicesAndDedicatedPrefixAreAllowed() {
        for name in ["Couli-1226-Test", "Couli 27 compatibility 1226", "Couli SE Binding QA", "Couli LocalCheck 27"] {
            XCTAssertNoThrow(try DedicatedSimulator.validate(name: name))
        }
    }
}
