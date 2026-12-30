import SwiftUI

public extension EnvironmentValues {
    /// 只有该页的系统标签被再次选中时改变。不触发下拉刷新或页面重建。
    @Entry var couliTabReselection = 0
}
