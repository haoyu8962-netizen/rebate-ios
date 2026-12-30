import Foundation

struct AgentFrame: Sendable {
    let id: Int
    let event: String
    let data: Data
}

/// 帧边界是空行，URLSession 的回调可以停在任意 UTF-8 字节上。
struct AgentStreamDecoder {
    enum Failure: Error {
        case malformed, tooLarge
    }

    private static let limit = 65_536
    private var line = Data()
    private var event: String?
    private var id: Int?
    private var payload = Data()
    private var first = true
    private var afterReturn = false

    mutating func feed(_ chunk: Data) throws -> [AgentFrame] {
        var frames: [AgentFrame] = []
        try feed(chunk) { frames.append($0) }
        return frames
    }

    /// 按完整帧交付。后续帧出错时同一个网络块里已读完的 meta 和消息不能一起丢失。
    mutating func feed(_ chunk: Data, emit: (AgentFrame) -> Void) throws {
        for byte in chunk {
            if afterReturn, byte == 10 {
                afterReturn = false
                continue
            }
            afterReturn = byte == 13
            if afterReturn || byte == 10 {
                if let frame = try endLine() {
                    emit(frame)
                }
            } else {
                try append(byte)
            }
        }
    }

    private mutating func append(_ byte: UInt8) throws {
        let separator = payload.isEmpty ? 0 : 1
        if line.count >= 5, line.count + payload.count + separator >= Self.limit + 5,
           line.starts(with: "data:".utf8) {
            let prefix = line.starts(with: "data: ".utf8) ? 6 : 5
            guard line.count - prefix + payload.count + separator < Self.limit else { throw Failure.tooLarge }
        }
        guard line.count < Self.limit + 16 else { throw Failure.malformed }
        line.append(byte)
    }

    private mutating func endLine() throws -> AgentFrame? {
        defer { line.removeAll(keepingCapacity: true) }
        if first {
            first = false
            if line.starts(with: [0xEF, 0xBB, 0xBF]) {
                line.removeFirst(3)
            }
        }
        guard !line.isEmpty else {
            if id == nil, event == nil, payload.isEmpty {
                return nil
            }
            guard let event, let id, !payload.isEmpty else { throw Failure.malformed }
            let frame = AgentFrame(id: id, event: event, data: payload)
            self.event = nil
            self.id = nil
            payload = Data()
            return frame
        }
        guard line.first != 58 else { return nil }
        guard let separator = line.firstIndex(of: 58) else { return nil }
        let field = line[..<separator]
        var value = line[line.index(after: separator)...]
        if value.first == 32 {
            value = value.dropFirst()
        }
        try consume(field, value: value)
        return nil
    }

    private mutating func consume(_ field: Data, value: Data) throws {
        if field.elementsEqual("data".utf8) {
            if !payload.isEmpty {
                payload.append(10)
            }
            guard payload.count + value.count <= Self.limit else { throw Failure.tooLarge }
            payload.append(value)
        } else if field.elementsEqual("event".utf8) {
            guard event == nil, !value.isEmpty, value.count <= 128,
                  let name = String(data: value, encoding: .utf8) else { throw Failure.malformed }
            event = name
        } else if field.elementsEqual("id".utf8) {
            guard id == nil, value.allSatisfy({ (48...57).contains($0) }),
                  let digits = String(data: value, encoding: .utf8), let number = Int(digits), number > 0 else {
                throw Failure.malformed
            }
            id = number
        }
    }
}
