import os

/// 配置日志（系统日志；只写键名，不写取值）。
enum ConfigLog {
    static let logger = Logger(subsystem: "com.couli.app", category: "config")

    static func invalidKey(_ key: String) {
        logger.warning("config: invalid value for \(key, privacy: .public), using default")
    }
}
