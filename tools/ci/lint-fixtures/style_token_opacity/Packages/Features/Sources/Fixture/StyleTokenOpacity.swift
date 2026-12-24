import SwiftUI

// 行尾标「拦」的每一行都必须报，其余行不得报（tools/ci/check-swiftlint-baseline.py --self-test 逐行核对）。
let tint = Color.clear.background(CouliColor.statusWarningText.opacity(0.1)) // 拦
let line = Color.clear.background(CouliColor.token("status.error.text").opacity(0.08)) // 拦
let picked = Color.clear.background(CouliColor.backgroundSurface.opacity(isSelected ? 0.3 : 0.4)) // 拦
