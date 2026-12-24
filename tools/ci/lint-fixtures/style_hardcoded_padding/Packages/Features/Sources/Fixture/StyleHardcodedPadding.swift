import SwiftUI

// 行尾标「拦」的每一行都必须报，其余行不得报（tools/ci/check-swiftlint-baseline.py --self-test 逐行核对）。
let all = Color.clear.padding(13) // 拦
let top = Color.clear.padding(.top, 1.5) // 拦
let edges = Color.clear.padding([.top, .leading], 12) // 拦
let either = Color.clear.padding(.top, wide ? 12 : CouliSpacing.s2) // 拦
let pulled = Color.clear.padding(.vertical, -13) // 拦
let nested = Color.clear.padding(edges(max(0, min(size, 1))), 13) // 拦
let insets = Color.clear.padding(EdgeInsets(top: 13, leading: 0, bottom: 0, trailing: 0)) // 拦
let typed = Color.clear.padding(CGFloat(13)) // 拦
