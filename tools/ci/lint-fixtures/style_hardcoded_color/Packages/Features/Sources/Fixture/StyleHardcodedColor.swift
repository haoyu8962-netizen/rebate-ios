import SwiftUI

// 行尾标「拦」的每一行都必须报，其余行不得报（tools/ci/check-swiftlint-baseline.py --self-test 逐行核对）。
let colors: [Color] = [
    Color(red: 1, green: 0.5, blue: 0), // 拦
    Color(.sRGB, red: 1, green: 0.5, blue: 0), // 拦
    Color(hex: "FF5500"), // 拦
    Color(white: 0.9), // 拦
    Color(uiColor: UIColor(red: 1, green: 0.5, blue: 0, alpha: 1)), // 拦
    Color(rgb: 0xFF5500), // 拦
    named("#FF5500"), // 拦
    named("#FF550080"), // 拦
]
