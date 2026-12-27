import CoreGraphics

/// 可选的邀请条只使用运营商按钮与协议之间的空白。容不下时退回有完整邀请条的短信页。
struct NumberAuthLayout {
    let bounds: CGRect
    let reserved: [CGRect]
    let privacy: CGRect

    func placement(for height: CGFloat, margin: CGFloat) -> CGRect? {
        guard height.isFinite, margin.isFinite, height > 0, margin >= 0, !bounds.isEmpty,
              privacy.minY.isFinite, !privacy.isEmpty else { return nil }
        let top = reserved.filter { !$0.isEmpty }.map(\.maxY).max() ?? bounds.minY
        let frame = CGRect(x: bounds.minX + margin, y: top + margin,
                           width: bounds.width - 2 * margin, height: height.rounded(.up))
        guard bounds.width > 2 * margin, bounds.contains(frame),
              frame.maxY + margin <= privacy.minY, !privacy.intersects(frame),
              !reserved.contains(where: { $0.intersects(frame) }) else { return nil }
        return frame
    }
}
