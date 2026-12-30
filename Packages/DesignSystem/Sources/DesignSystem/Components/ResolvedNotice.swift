import SwiftUI

/// 前置页面已解决的那一条提示。仅影响当前视图的呈现，不能改变表单值、业务状态或按钮可用性。
public struct ResolvedNotice: Equatable, Sendable {
    private let key: String
    private let id: Int

    public init(key: String, id: Int) {
        self.key = key
        self.id = id
    }

    public func matches(_ key: String, id: Int) -> Bool {
        key == self.key && id == self.id
    }
}

public extension EnvironmentValues {
    @Entry var resolvedNotice: ResolvedNotice?
}
