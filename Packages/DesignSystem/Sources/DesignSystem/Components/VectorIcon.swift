import Foundation
import UIKit

/// 只画 120 × 120 的静态图标，不创建页面、不加载字体或嵌入资源。支持的标签与素材服务的静态图形白名单一致。
public enum CouliVectorIcon {
    public static func image(_ data: Data) -> UIImage? {
        guard data.count <= 512 * 1024, let document = VectorDocument.parse(data),
              let context = CGContext(data: nil, width: 120, height: 120, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        do {
            let canvas = try VectorCanvas(document: document, context: context)
            try canvas.render()
            guard let image = context.makeImage() else { return nil }
            return UIImage(cgImage: image, scale: 3, orientation: .up)
        } catch {
            return nil
        }
    }
}

final class VectorNode {
    let name: String
    let attributes: [String: String]
    var children = [VectorNode]()

    init(_ name: String, _ attributes: [String: String]) {
        self.name = name
        self.attributes = attributes
    }

    var transform: CGAffineTransform {
        get throws { try VectorGeometry(attributes["transform"] ?? "").transform() }
    }
}

private final class VectorDocument: NSObject, XMLParserDelegate {
    private static let elements: Set<String> = [
        "svg", "g", "path", "circle", "ellipse", "rect", "line", "polyline", "polygon",
        "defs", "linearGradient", "radialGradient", "stop", "clipPath", "mask", "title", "desc",
    ]

    private var parents = [VectorNode]()
    private var elementsSeen = 0
    private(set) var root: VectorNode?
    private(set) var definitions: [String: VectorNode] = [:]

    static func parse(_ data: Data) -> VectorDocument? {
        guard let xml = String(data: data, encoding: .utf8)?.lowercased(),
              !xml.contains("<!"), !xml.contains("<?xml-stylesheet"), !xml.contains("\0") else { return nil }
        let parser = XMLParser(data: data)
        parser.shouldResolveExternalEntities = false
        parser.externalEntityResolvingPolicy = .never
        let document = VectorDocument()
        parser.delegate = document
        guard parser.parse(), document.root != nil, document.parents.isEmpty else { return nil }
        return document
    }

    func parser(_ parser: XMLParser, didStartElement name: String, namespaceURI _: String?,
                qualifiedName _: String?, attributes: [String: String] = [:]) {
        elementsSeen += 1
        guard Self.elements.contains(name), elementsSeen <= 2048, parents.count < 32,
              (elementsSeen == 1) == (name == "svg"), attributes.count <= 64,
              attributes.allSatisfy({ Self.allowed($0.key, $0.value) }) else {
            parser.abortParsing()
            return
        }
        let node = VectorNode(name, attributes)
        if let identifier = attributes["id"] {
            guard identifier.utf8.count <= 128, definitions[identifier] == nil else {
                parser.abortParsing()
                return
            }
            definitions[identifier] = node
        }
        if let parent = parents.last {
            parent.children.append(node)
        } else {
            root = node
        }
        parents.append(node)
    }

    func parser(_: XMLParser, didEndElement _: String, namespaceURI _: String?, qualifiedName _: String?) {
        _ = parents.popLast()
    }

    private static func allowed(_ name: String, _ value: String) -> Bool {
        let key = name.lowercased()
        let lower = value.lowercased()
        if key == "xmlns" {
            return value == "http://www.w3.org/2000/svg"
        }
        if key == "xmlns:xlink" {
            return value == "http://www.w3.org/1999/xlink"
        }
        guard !key.hasPrefix("on"), !key.contains(":"), key != "href", key != "style",
              !lower.contains(":"), !lower.contains("\\"), !lower.contains("@") else { return false }
        return !lower.contains("url(") || lower
            .range(of: #"^url\(#[a-z0-9_.-]+\)$"#, options: .regularExpression) != nil
    }
}

private final class VectorCanvas {
    typealias Failure = VectorGeometry.Failure
    private let context: CGContext
    private let root: VectorNode
    private let definitions: [String: VectorNode]
    private let viewport: CGRect
    private var budget = 4096
    private var painted = false
    private static let inherited: Set<String> = [
        "fill", "fill-rule", "stroke", "stroke-width", "stroke-linecap", "stroke-linejoin", "stroke-dasharray",
        "stroke-dashoffset", "stroke-miterlimit", "stroke-opacity", "fill-opacity", "color", "clip-rule",
    ]

    init(document: VectorDocument, context: CGContext) throws {
        guard let root = document.root else { throw Failure.invalid }
        self.context = context
        self.root = root
        definitions = document.definitions
        let attrs = root.attributes
        if let viewBox = attrs["viewBox"] {
            let rect = try VectorGeometry(viewBox).numbers(limit: 4)
            guard rect.count == 4 else { throw Failure.invalid }
            viewport = CGRect(x: rect[0], y: rect[1], width: rect[2], height: rect[3])
        } else {
            viewport = try CGRect(x: 0, y: 0, width: VectorGeometry.scalar(attrs["width"], fallback: 120, unit: 120),
                                  height: VectorGeometry.scalar(attrs["height"], fallback: 120, unit: 120))
        }
        guard viewport.size.width >= 0.01, viewport.size.height >= 0.01 else { throw Failure.invalid }
    }

    func render() throws {
        context.translateBy(x: 0, y: 120)
        context.scaleBy(x: 1, y: -1)
        let horizontal = 120 / viewport.width
        let vertical = 120 / viewport.height
        let alignment = root.attributes["preserveAspectRatio"] ?? "xMidYMid meet"
        if alignment == "none" {
            context.scaleBy(x: horizontal, y: vertical)
        } else {
            let ratio = alignment.hasSuffix("slice") ? max(horizontal, vertical) : min(horizontal, vertical)
            let left: CGFloat = alignment.contains("xMin") ? 0 : (alignment.contains("xMax") ? 1 : 0.5)
            let top: CGFloat = alignment.contains("YMin") ? 0 : (alignment.contains("YMax") ? 1 : 0.5)
            context.translateBy(x: (120 - viewport.width * ratio) * left, y: (120 - viewport.height * ratio) * top)
            context.scaleBy(x: ratio, y: ratio)
        }
        context.translateBy(x: -viewport.minX, y: -viewport.minY)
        try draw(root, style: [:])
        guard painted else { throw Failure.invalid }
    }

    private func enter(_ node: VectorNode) throws {
        budget -= 1
        guard budget >= 0, !Task.isCancelled else { throw Failure.invalid }
        context.concatenate(try node.transform)
        let matrix = context.ctm
        guard [matrix.a, matrix.b, matrix.c, matrix.d, matrix.tx, matrix.ty].allSatisfy({
            $0.isFinite && abs($0) <= 1e6
        }) else { throw Failure.invalid }
    }

    private func draw(_ node: VectorNode, style: [String: String]) throws {
        let attrs = node.attributes
        guard attrs["display"] != "none", attrs["visibility"] != "hidden" else { return }
        switch node.name {
        case "title", "desc", "defs", "linearGradient", "radialGradient", "mask", "clipPath": return
        default: break
        }
        context.saveGState()
        defer { context.restoreGState() }
        try enter(node)
        let opacity = try VectorPaint.opacity(attrs["opacity"])
        guard opacity > 0 else { return }
        if opacity < 1 {
            context.setAlpha(opacity)
            context.beginTransparencyLayer(auxiliaryInfo: nil)
        }
        defer {
            if opacity < 1 {
                context.endTransparencyLayer()
            }
        }
        try clip(attrs["clip-path"], kind: "clipPath")
        try clip(attrs["mask"], kind: "mask")
        let next = style.merging(attrs.filter { Self.inherited.contains($0.key) }) { _, value in value }
        if node.name == "svg" || node.name == "g" {
            for child in node.children {
                try draw(child, style: next)
            }
        } else {
            let path = try VectorGeometry.shape(node.name, attrs, viewport: viewport)
            let paint = VectorPaint(context: context, style: next, viewport: viewport, definitions: definitions)
            try paint.apply(path)
            painted = true
        }
    }

    /// 只接受文档内的静态几何裁剪和不透明白色遮罩。其他遮罩退回系统图标，避免画错。
    private func clip(_ value: String?, kind: String) throws {
        guard let value, value != "none" else { return }
        guard let key = VectorPaint.localID(value), let node = definitions[key], node.name == kind,
              node.attributes["clipPathUnits"] != "objectBoundingBox",
              node.attributes["maskContentUnits"] != "objectBoundingBox" else { throw Failure.invalid }
        let clip = CGMutablePath()
        for child in node.children {
            budget -= 1
            guard budget >= 0 else { throw Failure.invalid }
            if kind == "mask" {
                let fill = child.attributes["fill"]?.lowercased() ?? "black"
                guard try VectorPaint.color(fill).components?.allSatisfy({ $0 == 1 }) == true,
                      try VectorPaint.opacity(child.attributes["opacity"]) == 1,
                      try VectorPaint.opacity(child.attributes["fill-opacity"]) == 1 else { throw Failure.invalid }
            }
            let path = try VectorGeometry.shape(child.name, child.attributes, viewport: viewport)
            try clip.addPath(path, transform: child.transform.concatenating(node.transform))
        }
        guard !clip.isEmpty else { throw Failure.invalid }
        context.addPath(clip)
        context.clip(using: node.attributes["clip-rule"] == "evenodd" ? .evenOdd : .winding)
    }
}
