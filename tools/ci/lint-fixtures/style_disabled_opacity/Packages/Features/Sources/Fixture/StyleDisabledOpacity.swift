import SwiftUI

// 行尾标「拦」的每一行都必须报，其余行不得报（tools/ci/check-swiftlint-baseline.py --self-test 逐行核对）。
let button = Color.clear.opacity(enabled ? 1 : 0.5) // 拦
let blocked = Color.clear.opacity(state.blocked ? 0.5 : 1) // 拦
let tinted = Color.clear.background(CouliColor.textPrimary.opacity(enabled ? 1 : 0.5)) // 拦
let nested = Color.clear.opacity(allows(any(of: [state])) ? 1 : 0.4) // 拦
// 下一行拦
let wrapped = CouliColor.textInverse.opacity(
    isEnabled ? 1 : 0.5
)
let renamed = Color.clear.background(CouliColor.textInverse.opacity(isPressedNow ? 0.5 : 1)) // 拦
