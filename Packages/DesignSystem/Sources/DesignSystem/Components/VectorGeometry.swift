import SwiftUI

/// 运营图标复用内置图标的画笔。输入仅允许有限数值和固定参数个数，不把 XML 或任意字符串交给系统页面容器。
struct VectorGeometry {
    typealias Attributes = [String: String]
    enum Failure: Error { case invalid }

    private static let arity: [Character: Int] = [
        "M": 2, "L": 2, "H": 1, "V": 1, "C": 6, "S": 4, "Q": 4, "T": 2, "A": 7, "Z": 0,
    ]

    private let scanner: Scanner

    init(_ text: String) {
        scanner = Scanner(string: text)
        scanner.locale = Locale(identifier: "en_US_POSIX")
        scanner.charactersToBeSkipped = CharacterSet(charactersIn: " \t\r\n,")
    }

    private func number() throws -> CGFloat {
        guard let value = scanner.scanDouble(), value.isFinite, abs(value) <= 1_000_000 else {
            throw Failure.invalid
        }
        return CGFloat(value)
    }

    private func flag() throws -> CGFloat {
        if scanner.scanString("0") != nil {
            return 0
        }
        if scanner.scanString("1") != nil {
            return 1
        }
        throw Failure.invalid
    }

    func numbers(limit: Int = 8192) throws -> [CGFloat] {
        var result: [CGFloat] = []
        while !scanner.isAtEnd {
            guard result.count < limit else { throw Failure.invalid }
            try result.append(number())
        }
        return result
    }

    func commands() throws -> CGPath {
        var builder = SVGPathBuilder()
        var previous: Character?
        var segments = 0
        while !scanner.isAtEnd {
            guard segments < 8192, let token = scanner.scanCharacter(), token.isASCII else { throw Failure.invalid }
            let command: Character
            if token.isLetter {
                command = token
            } else if let previous {
                scanner.currentIndex = scanner.string.index(before: scanner.currentIndex)
                command = previous
            } else {
                throw Failure.invalid
            }
            let upper = Character(command.uppercased())
            guard let count = Self.arity[upper], segments > 0 || upper == "M" else { throw Failure.invalid }
            var args: [CGFloat] = []
            for index in 0..<count {
                try args.append(upper == "A" && (3...4).contains(index) ? flag() : number())
            }
            if upper == "A" {
                guard args.prefix(2).allSatisfy({ $0 == 0 || $0 >= 0.0001 }) else { throw Failure.invalid }
            }
            builder.apply(command, args)
            previous = Self.next(after: command)
            segments += 1
        }
        let path = builder.path.cgPath
        guard segments > 0, path.boundingBox.width < 1e7, path.boundingBox.height < 1e7 else { throw Failure.invalid }
        return path
    }

    private static func next(after command: Character) -> Character? {
        switch command {
        case "Z", "z": nil
        case "M": "L"
        case "m": "l"
        default: command
        }
    }

    func transform() throws -> CGAffineTransform {
        var matrix = CGAffineTransform.identity
        var remaining = 64
        while !scanner.isAtEnd {
            guard remaining > 0, let name = scanner.scanCharacters(from: .letters),
                  scanner.scanString("(") != nil, let data = scanner.scanUpToString(")"),
                  scanner.scanString(")") != nil else { throw Failure.invalid }
            let values = try VectorGeometry(data).numbers(limit: 6)
            matrix = try Self.change(name, values).concatenating(matrix)
            remaining -= 1
        }
        guard [matrix.a, matrix.b, matrix.c, matrix.d, matrix.tx, matrix.ty].allSatisfy({
            $0.isFinite && abs($0) <= 1e6
        }) else { throw Failure.invalid }
        return matrix
    }

    private static func change(_ name: String, _ values: [CGFloat]) throws -> CGAffineTransform {
        guard let first = values.first else { throw Failure.invalid }
        let angle = first * .pi / 180
        switch (name, values.count) {
        case ("translate", 1...2):
            return CGAffineTransform(translationX: first, y: values.dropFirst().first ?? 0)
        case ("scale", 1...2):
            return CGAffineTransform(scaleX: first, y: values.dropFirst().first ?? first)
        case ("rotate", 1):
            return CGAffineTransform(rotationAngle: angle)
        case ("rotate", 3):
            return CGAffineTransform(translationX: values[1], y: values[2])
                .rotated(by: angle).translatedBy(x: -values[1], y: -values[2])
        case ("skewX", 1): return CGAffineTransform(a: 1, b: 0, c: tan(angle), d: 1, tx: 0, ty: 0)
        case ("skewY", 1): return CGAffineTransform(a: 1, b: tan(angle), c: 0, d: 1, tx: 0, ty: 0)
        case ("matrix", 6):
            return CGAffineTransform(a: first, b: values[1], c: values[2], d: values[3], tx: values[4], ty: values[5])
        default: throw Failure.invalid
        }
    }

    static func scalar(_ value: String?, fallback: CGFloat = 0, unit: CGFloat = 1) throws -> CGFloat {
        guard var value else { return fallback }
        value = value.trimmingCharacters(in: .whitespacesAndNewlines)
        var scale: CGFloat = 1
        if value.hasSuffix("px") {
            value.removeLast(2)
        } else if value.hasSuffix("%") {
            scale = unit / 100
            value.removeLast()
        }
        guard let raw = Double(value), raw.isFinite, abs(raw) <= 1e6 else { throw Failure.invalid }
        return CGFloat(raw) * scale
    }

    static func shape(_ tag: String, _ attrs: Attributes, viewport: CGRect) throws -> CGPath {
        func xValue(_ key: String) throws -> CGFloat {
            try scalar(attrs[key], unit: viewport.width)
        }
        func yValue(_ key: String) throws -> CGFloat {
            try scalar(attrs[key], unit: viewport.height)
        }
        switch tag {
        case "path":
            return try VectorGeometry(attrs["d"] ?? "").commands()
        case "rect":
            let rect = try CGRect(x: xValue("x"), y: yValue("y"), width: xValue("width"), height: yValue("height"))
            let radiusX = try scalar(attrs["rx"] ?? attrs["ry"], unit: viewport.width)
            let radiusY = try scalar(attrs["ry"] ?? attrs["rx"], unit: viewport.height)
            guard !rect.isEmpty, radiusX >= 0, radiusY >= 0 else { throw Failure.invalid }
            return CGPath(roundedRect: rect, cornerWidth: min(radiusX, rect.width / 2),
                          cornerHeight: min(radiusY, rect.height / 2), transform: nil)
        case "circle", "ellipse":
            let radiusX = try xValue(tag == "circle" ? "r" : "rx")
            let radiusY = try tag == "circle" ? radiusX : yValue("ry")
            guard radiusX > 0, radiusY > 0 else { throw Failure.invalid }
            let rect = try CGRect(x: xValue("cx") - radiusX, y: yValue("cy") - radiusY,
                                  width: radiusX * 2, height: radiusY * 2)
            return CGPath(ellipseIn: rect, transform: nil)
        case "line":
            let line = CGMutablePath()
            try line.move(to: CGPoint(x: xValue("x1"), y: yValue("y1")))
            try line.addLine(to: CGPoint(x: xValue("x2"), y: yValue("y2")))
            return line
        case "polyline", "polygon":
            return try polygon(attrs["points"] ?? "", closed: tag == "polygon")
        default: throw Failure.invalid
        }
    }

    private static func polygon(_ data: String, closed: Bool) throws -> CGPath {
        let points = try VectorGeometry(data).numbers()
        guard points.count >= 4, points.count.isMultiple(of: 2) else { throw Failure.invalid }
        let path = CGMutablePath()
        path.addLines(between: stride(from: 0, to: points.count, by: 2).map {
            CGPoint(x: points[$0], y: points[$0 + 1])
        })
        if closed {
            path.closeSubpath()
        }
        return path
    }
}
