import Foundation

/// 仅辨认平台 data-copy-file.ts 输出的 ZIP32 外层结构，拒绝明文、混装或截断的响应。
/// 不解压、不读取内容和提取码，不将结构检查当作内容认证。
enum CopyArchive {
    private static let extra: [UInt8] = [1, 0x99, 7, 0, 2, 0, 65, 69, 3]

    static func verify(_ url: URL) throws {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        let size = try handle.seekToEnd()
        guard size >= 22, size <= UInt64(UInt32.max) else { throw CopyFileTransfer.Failure.invalidArchive }
        let end = Int(size) - 22
        let footer = try segment(handle, at: end, count: 22)
        let count = footer.uint16(10)
        var directory = footer.uint32(16)
        guard footer.uint32(0) == 0x0605_4B50, footer.uint32(4) == 0,
              footer.uint16(8) == count, count > 0, footer.uint16(20) == 0,
              directory + footer.uint32(12) == end else { throw CopyFileTransfer.Failure.invalidArchive }
        let start = directory
        var offset = 0
        for _ in 0..<count {
            try Task.checkCancellation()
            let header = try segment(handle, at: offset, count: 30)
            let record = try segment(handle, at: directory, count: 46)
            guard record.uint32(0) == 0x0201_4B50, record.uint32(42) == offset, record.uint32(32) == 0,
                  header.uint32(0) == 0x0403_4B50, header[4..<30].elementsEqual(record[6..<32]),
                  header.uint16(6) & 1 == 1, header.uint16(8) == 99, header.uint32(18) >= 28,
                  (1...100).contains(header.uint16(26)), header.uint16(28) == 11 else {
                throw CopyFileTransfer.Failure.invalidArchive
            }
            let length = header.uint16(26) + 11
            let local = try segment(handle, at: offset + 30, count: length)
            let central = try segment(handle, at: directory + 46, count: length)
            guard local == central, local.suffix(11).starts(with: extra) else {
                throw CopyFileTransfer.Failure.invalidArchive
            }
            offset += 30 + length + header.uint32(18)
            directory += 46 + length
        }
        guard offset == start, directory == end else { throw CopyFileTransfer.Failure.invalidArchive }
    }

    private static func segment(_ file: FileHandle, at offset: Int, count: Int) throws -> Data {
        try file.seek(toOffset: UInt64(offset))
        guard let data = try file.read(upToCount: count), data.count == count else {
            throw CopyFileTransfer.Failure.invalidArchive
        }
        return data
    }
}

private extension Data {
    func uint16(_ offset: Int) -> Int {
        Int(self[offset]) + (Int(self[offset + 1]) << 8)
    }

    func uint32(_ offset: Int) -> Int {
        uint16(offset) + (uint16(offset + 2) << 16)
    }
}
