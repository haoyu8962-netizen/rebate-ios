import SwiftUI

// 行尾标「拦」的每一行都必须报，其余行不得报（tools/ci/check-swiftlint-baseline.py --self-test 逐行核对）。
let square = Color.clear.frame(width: 40, height: 40) // 拦
let dot = Color.clear.frame(width: active ? CouliSpacing.s4 : 6) // 拦
// 下一行拦
let wrapped = Color.clear.frame(
    maxWidth: .infinity,
    minHeight: 200
)
let nested = Color.clear.frame(width: max(0, min(size, limit(size))), height: 13) // 拦
let typed = Color.clear.frame(height: CGFloat(44)) // 拦
