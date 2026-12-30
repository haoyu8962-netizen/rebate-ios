/// 搜索和订单共用「当前筛选」的显示顺序及分隔符（BR-TEXT-14 表 C）。
public extension CouliFormat {
    static func filterConditions(_ labels: [String]) -> String {
        labels.filter { !$0.isEmpty }.joined(separator: "、")
    }
}
