import SwiftUI

// 行尾标「拦」的每一行都必须报，其余行不得报（tools/ci/check-swiftlint-baseline.py --self-test 逐行核对）。
enum Metric {
    static let maxWidth: CGFloat = 600 // 拦
    static let ratio: CGFloat = 0.62 // 拦
}
let inferredWidth = CGFloat(600) // 拦
