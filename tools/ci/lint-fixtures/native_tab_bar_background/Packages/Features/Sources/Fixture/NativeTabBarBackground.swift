import SwiftUI

// 行尾标「拦」的每一行都必须报，其余行不得报（tools/ci/check-swiftlint-baseline.py --self-test 逐行核对）。
let filled = Color.clear.toolbarBackground(Color.white, for: .tabBar) // 拦
let hidden = Color.clear.toolbarBackground(.hidden, for: .tabBar) // 拦
let nested = Color.clear.toolbarBackground(Color.red.opacity(Double(max(0, 1))), for: .tabBar) // 拦
