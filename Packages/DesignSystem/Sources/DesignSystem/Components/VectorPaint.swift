import CoreGraphics
import Foundation

struct VectorPaint {
    typealias Failure = VectorGeometry.Failure

    let context: CGContext
    let style: [String: String]
    let viewport: CGRect
    let definitions: [String: VectorNode]

    static func opacity(_ value: String?) throws -> CGFloat {
        try max(0, min(1, VectorGeometry.scalar(value, fallback: 1)))
    }

    static func localID(_ value: String) -> String? {
        guard value.hasPrefix("url(#"), value.hasSuffix(")") else { return nil }
        return String(value.dropFirst(5).dropLast())
    }

    func apply(_ path: CGPath) throws {
        let fill = style["fill"] ?? "black"
        let stroke = style["stroke"] ?? "none"
        if fill != "none" {
            let rule: CGPathFillRule = style["fill-rule"] == "evenodd" ? .evenOdd : .winding
            try paint(path, fill, alpha: Self.opacity(style["fill-opacity"]), rule: rule)
        }
        if stroke != "none" {
            try outline(path, stroke)
        }
    }

    private func outline(_ path: CGPath, _ stroke: String) throws {
        let width = try VectorGeometry.scalar(style["stroke-width"], fallback: 1)
        guard width > 0 else { return }
        let cap: CGLineCap = switch style["stroke-linecap"] {
        case "round": .round
        case "square": .square
        default: .butt
        }
        let join: CGLineJoin = switch style["stroke-linejoin"] {
        case "round": .round
        case "bevel": .bevel
        default: .miter
        }
        var shape = path
        if let dash = style["stroke-dasharray"], dash != "none" {
            let values = try VectorGeometry(dash).numbers(limit: 64)
            let phase = try VectorGeometry.scalar(style["stroke-dashoffset"])
            guard !values.isEmpty, values.allSatisfy({ $0 >= 0.01 }),
                  (path.boundingBox.width + path.boundingBox.height) < values.reduce(0, +) * 4096 else {
                throw Failure.invalid
            }
            shape = path.copy(dashingWithPhase: phase, lengths: values)
        }
        let miter = try VectorGeometry.scalar(style["stroke-miterlimit"], fallback: 4)
        let result = shape.copy(strokingWithWidth: width, lineCap: cap, lineJoin: join, miterLimit: max(1, miter))
        try paint(result, stroke, alpha: Self.opacity(style["stroke-opacity"]), rule: .winding)
    }

    private func paint(_ path: CGPath, _ color: String, alpha: CGFloat, rule: CGPathFillRule) throws {
        context.saveGState()
        defer { context.restoreGState() }
        context.setAlpha(alpha)
        context.addPath(path)
        if let identifier = Self.localID(color) {
            guard let node = definitions[identifier] else { throw Failure.invalid }
            context.clip(using: rule)
            try gradient(node, rect: path.boundingBoxOfPath)
        } else {
            let name = color.lowercased() == "currentcolor" ? style["color"] ?? "black" : color
            context.setFillColor(try Self.color(name))
            context.fillPath(using: rule)
        }
    }

    private func gradient(_ node: VectorNode, rect: CGRect) throws {
        guard !rect.isEmpty, ["linearGradient", "radialGradient"].contains(node.name),
              !node.children.isEmpty, node.children.count <= 128 else { throw Failure.invalid }
        let attrs = node.attributes
        var colors = [CGColor]()
        var locations = [CGFloat]()
        for stop in node.children {
            guard stop.name == "stop" else { throw Failure.invalid }
            let value = stop.attributes
            let opacity = try Self.opacity(value["stop-opacity"])
            let color = try Self.color(value["stop-color"] ?? "black")
            colors.append(color.copy(alpha: color.alpha * opacity) ?? color)
            let offset = try VectorGeometry.scalar(value["offset"])
            locations.append(min(1, max(locations.last ?? 0, offset)))
        }
        let space = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
        guard let gradient = CGGradient(colorsSpace: space, colors: colors as CFArray, locations: locations)
        else { throw Failure.invalid }
        let userSpace = attrs["gradientUnits"] == "userSpaceOnUse"
        if !userSpace {
            context.translateBy(x: rect.minX, y: rect.minY)
            context.scaleBy(x: rect.width, y: rect.height)
        }
        try context.concatenate(VectorGeometry(attrs["gradientTransform"] ?? "").transform())
        try draw(gradient, node, width: userSpace ? viewport.width : 1, height: userSpace ? viewport.height : 1)
    }

    private func draw(_ gradient: CGGradient, _ node: VectorNode, width: CGFloat, height: CGFloat) throws {
        let attrs = node.attributes
        let options: CGGradientDrawingOptions = [.drawsBeforeStartLocation, .drawsAfterEndLocation]
        if node.name == "linearGradient" {
            let start = try CGPoint(x: VectorGeometry.scalar(attrs["x1"], unit: width),
                                    y: VectorGeometry.scalar(attrs["y1"], unit: height))
            let end = try CGPoint(x: VectorGeometry.scalar(attrs["x2"] ?? "100%", unit: width),
                                  y: VectorGeometry.scalar(attrs["y2"], unit: height))
            context.drawLinearGradient(gradient, start: start, end: end, options: options)
        } else {
            let end = try CGPoint(x: VectorGeometry.scalar(attrs["cx"] ?? "50%", unit: width),
                                  y: VectorGeometry.scalar(attrs["cy"] ?? "50%", unit: height))
            let start = try CGPoint(x: VectorGeometry.scalar(attrs["fx"], fallback: end.x, unit: width),
                                    y: VectorGeometry.scalar(attrs["fy"], fallback: end.y, unit: height))
            let radius = try VectorGeometry.scalar(attrs["r"] ?? "50%", unit: width)
            guard radius > 0 else { throw Failure.invalid }
            context.drawRadialGradient(gradient, startCenter: start, startRadius: 0, endCenter: end,
                                       endRadius: radius, options: options)
        }
    }

    private static let names = [
        "black": "000000", "white": "ffffff", "transparent": "00000000", "red": "ff0000",
        "green": "008000", "lime": "00ff00", "blue": "0000ff", "yellow": "ffff00", "orange": "ffa500",
        "purple": "800080", "teal": "008080", "gray": "808080", "grey": "808080", "pink": "ffc0cb",
        "navy": "000080", "silver": "c0c0c0", "cyan": "00ffff", "magenta": "ff00ff",
    ]

    static func color(_ raw: String) throws -> CGColor {
        let value = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if value.hasPrefix("rgb"), value.hasSuffix(")") {
            return try rgb(value)
        }
        guard var hex = value.hasPrefix("#") ? String(value.dropFirst()) : names[value] else { throw Failure.invalid }
        if hex.count == 3 || hex.count == 4 {
            hex = hex.map { "\($0)\($0)" }.joined()
        }
        if hex.count == 6 {
            hex += "ff"
        }
        guard hex.utf8.count == 8, hex.allSatisfy(\.isHexDigit), let number = UInt32(hex, radix: 16)
        else { throw Failure.invalid }
        func channel(_ shift: Int) -> CGFloat {
            CGFloat((number >> shift) & 255) / 255
        }
        return CGColor(srgbRed: channel(24), green: channel(16), blue: channel(8), alpha: channel(0))
    }

    private static func rgb(_ value: String) throws -> CGColor {
        guard value.hasPrefix("rgb(") || value.hasPrefix("rgba(") else { throw Failure.invalid }
        let components = value.dropFirst(value.hasPrefix("rgba(") ? 5 : 4).dropLast().split {
            $0 == "," || $0 == "/" || $0.isWhitespace
        }
        guard (3...4).contains(components.count) else { throw Failure.invalid }
        func channel(_ index: Int) throws -> CGFloat {
            let item = String(components[index])
            let number = try VectorGeometry.scalar(item, unit: 255)
            return max(0, min(1, number / 255))
        }
        let alpha = try components.count == 4 ? opacity(String(components[3])) : 1
        return try CGColor(srgbRed: channel(0), green: channel(1), blue: channel(2), alpha: alpha)
    }
}
