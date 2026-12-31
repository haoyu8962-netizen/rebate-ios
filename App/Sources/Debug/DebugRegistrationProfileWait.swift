#if DEBUG
import Foundation

/// 新号登录后等账号资料的时长（只在 Debug / Staging 编译）。模拟器卡顿超过 5 秒时，应用会按设计跳过「填写邀请码」页，
/// 看这一页的 UI 测试因此偶发失败。用例可用启动参数调长等待；只在同时启用本机假登录服务时生效，只能调长、不能调短。
enum DebugRegistrationProfileWait {
    static let argument = "-CouliUITestRegistrationProfileWaitSec"
    static let defaultSeconds: UInt64 = 5
    static let maximumSeconds: UInt64 = 120

    static func nanoseconds(arguments: [String] = ProcessInfo.processInfo.arguments) -> UInt64 {
        seconds(arguments) * 1_000_000_000
    }

    private static func seconds(_ arguments: [String]) -> UInt64 {
        guard arguments.contains(DebugFakeLoginServer.launchArgument),
              let index = arguments.firstIndex(of: argument), index == arguments.lastIndex(of: argument),
              arguments.indices.contains(index + 1), let value = UInt64(arguments[index + 1]),
              (defaultSeconds...maximumSeconds).contains(value) else { return defaultSeconds }
        return value
    }
}
#endif
