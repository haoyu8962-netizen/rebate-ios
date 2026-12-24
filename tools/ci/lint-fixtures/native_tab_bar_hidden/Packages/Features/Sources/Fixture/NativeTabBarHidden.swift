import SwiftUI

// 行尾标「拦」的每一行都必须报，其余行不得报（tools/ci/check-swiftlint-baseline.py --self-test 逐行核对）。
let hidden = Color.clear.toolbar(.hidden, for: .tabBar) // 拦
let both = Color.clear.toolbar(.hidden, for: .navigationBar, .tabBar) // 拦
let sometimes = Color.clear.toolbar(isDetail ? .hidden : .visible, for: .tabBar) // 拦
